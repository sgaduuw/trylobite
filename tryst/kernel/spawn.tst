// Starting programs: a slot of the process table, a new address space (space.tst),
// and what the program finds there. Its image comes from the kernel's own (spawn),
// or from a file, through the block windows of the file server, which reads it
// (spawnw, spawnas, loadw).

use cred;
use cred::RunAs;
use desc;
use ipc;
use jobs;
use kdata;
use layout::ARG_MAX;
use layout::BLOCK_W0;
use layout::ENV_MAX;
use layout::EXEC_HEAD;
use layout::EXEC_LOW;
use layout::EXEC_MAGIC;
use layout::EXEC_SIZE;
use layout::E_2BIG;
use layout::E_FAULT;
use layout::E_INVAL;
use layout::E_NOMEM;
use layout::E_NOPROC;
use layout::E_NOPROG;
use layout::E_NOSLOT;
use layout::E_PERM;
use layout::FOR_SELF;
use layout::KEEP_ID;
use layout::LEAF_HALF;
use layout::LOADW_ABANDON;
use layout::NO_PARENT;
use layout::NPROC;
use layout::PAGE;
use layout::PAGES_PER_PROCESS;
use layout::PATH_MAX;
use layout::PCB_A0;
use layout::PCB_A1;
use layout::PCB_A2;
use layout::PCB_A3;
use layout::PCB_A4;
use layout::PCB_A5;
use layout::PCB_ENVP;
use layout::PCB_FILE;
use layout::PCB_GP;
use layout::PCB_IMGSIZE;
use layout::PCB_LOADED;
use layout::PCB_LOADER;
use layout::PCB_PARENT;
use layout::PCB_PC;
use layout::PCB_SIZE;
use layout::PCB_SP;
use layout::PCB_SPACE;
use layout::RA_GID;
use layout::RA_RGID;
use layout::RA_RUID;
use layout::RA_UID;
use layout::RUNAS;
use layout::SIGKILL;
use layout::SP_ALIGN;
use layout::STACK_LEAF;
use layout::ST_EXITED;
use layout::ST_LOADING;
use layout::USER_GP;
use layout::USER_SP;
use layout::V_BLOCK;
use layout::V_USER;
use layout::WAIT_KILLED;
use lock;
use mem::page_at;
use mem::page_left;
use mem::record;
use mem::user_at;
use pages;
use proc::Proc;
use proc::is_pid;
use proc::lock_proc;
use proc::proc_held;
use proc::unlock_proc;
use procinfo;
use sched;
use signal;
use space;
use space::window_page;
use thread;
use word::copy;
use word::load;
use word::load_tryte;
use word::store;
use word::store_tryte;
use word::clear;

// A program's arguments: `len` trytes at `at` in its parent's memory, `count`
// strings that each end in a 0.
#[derive(Copy, Clone)]
struct Args {
    at: Word,
    len: Word,
    count: Word,
}

// A free slot of the process table, starting after the last one handed out, so a
// process number is not reused until the table wraps: a message meant for a
// process that just exited should not reach a new one. None when every slot is
// taken. Under PROC, as are claim and next_slot.
pub fn free_slot() -> Option[Proc] {
    debug_assert(proc_held());
    let mut at = kdata::next_slot();
    for _ in 0..NPROC {
        if at >= Proc::end() {
            at = kdata::procs_at(); // wrap around
        }
        let s = Proc::at(at);
        if s.state() == ST_EXITED {
            return Some(s);
        }
        at += PCB_SIZE;
    }
    None
}

// Make free slot `s` a new tenant's, in the address space of process `own` (`s`
// itself for a process): a zeroed record, whose translations no hart holds yet.
// The next free_slot looks after it.
pub fn claim(s: Proc, own: Proc) {
    debug_assert(proc_held());
    // Under its lock, which a hart that read the slot before it was freed may
    // hold or wait on (design section 3.3): one that takes it next finds the new
    // tenant whole. The lists' SCHED after it (design 6).
    s.lock();
    sched::unlist(s); // its last tenant may still be on the lists
    // All but its locks, F, D and P, the record's last three words.
    clear(s.addr() - 1, PCB_SIZE - 9);
    s.set(PCB_SPACE, own.pid()); // before anything reaches its descriptors
    // The slot's last tenant had this ASID: a new epoch makes each hart drop its
    // translations before running the new one (see resume). PROC's and the slot's
    // lock's (design 3.1), as resume reads it once the thread is made ready.
    let epoch = kdata::epochs_at() + 3 * s.pid();
    store(epoch, load(epoch) + 1);
    s.unlock();
    kdata::set_next_slot(s.next().addr());
}

// `n`, 0 or more, rounded up to a multiple of `unit`.
fn up_to(n: Word, unit: Word) -> Word {
    (n + unit - 1) / unit * unit
}

// Start a program in a free slot, as a child of process `par`, or init with None:
// the build's image from page `image` on, or with `image` 0 what its loader will
// give it (load_part), its pages zeroed and the process not ready yet. The image takes
// `above` pages above the process's own. Its process number, or E_NOSLOT, E_NOMEM
// or E_PERM, or what env_len says of the parent's environment.
//
// Its stack starts as Unix's exec lays one out: its environment, a copy of its
// parent's, just below USER_SP; below that its arguments, which the caller found
// in the parent's memory; below those a word per argument holding its address and
// a 0 word (argv); and sp below all of it. It starts with a0 = `first` (argc,
// but init's `how`), a1 = argv and a2 = the environment.
// Under PROC: the slot, the parent, and what the child inherits (desc::inherit
// among them, which burial's descriptor walk must not cross).
fn spawn(par: Option[Proc], image: Word, above: Word, args: Args, first: Word) -> Word {
    debug_assert(proc_held());
    let nenv = match par {
        Some(par) => env_len(par, par.get(PCB_ENVP)),
        None => 1, // a lone 0: an empty one
    };
    if nenv < 0 {
        return nenv;
    }
    if kdata::down() != 0 {
        return E_PERM; // init has died: programs only end now
    }
    let s = match free_slot() {
        Some(s) => s,
        None => return E_NOSLOT,
    };

    // Where they go. There is a 0 below the environment; above it is the image
    // (USER_SP), not a 0, so the block ends in its own two (below).
    let env_at = USER_SP - 1 - nenv;
    let str_at = env_at - 1 - args.len;
    let argv_at = USER_SP - up_to(USER_SP - str_at + 2 + 3 * args.count, 3);
    let stack = space::stack_pages(argv_at - 1);
    debug_assert(stack <= -STACK_LEAF); // ARG_MAX and ENV_MAX see to it

    // Reserve memory before taking any.
    if !pages::reserve(PAGES_PER_PROCESS + above + stack) {
        return E_NOMEM;
    }
    claim(s, s);
    space::make(s, image, above);
    space::stack_to(s, 0, stack); // claim cleared PCB_STACK: none yet
    s.set(PCB_FILE, if image == 0 { 1 } else { 0 }); // a program file may not drive a device
    s.set(PCB_PARENT, NO_PARENT);
    let mut argc = first;
    if let Some(par) = par {
        s.set(PCB_PARENT, par.pid());
        desc::inherit(s, par);
        cred::inherit(s, par);
        jobs::join(s, par); // the group its parent chose for it
        signal::inherit(s, par); // what it ignores and blocks
        lock::hold_ticks(kdata::env_hold()); // an environ's window, in tests
        ipc::copy_mem(par, par.get(PCB_ENVP), s, env_at, nenv);
        // Its end where env_len found it: the parent's threads may have written
        // over the block since, as its memory is theirs.
        store_tryte(user_at(s, env_at + nenv - 1), 0);
        if nenv > 1 {
            store_tryte(user_at(s, env_at + nenv - 2), 0);
        }
        if args.count > 0 {
            ipc::copy_mem(par, args.at, s, str_at, args.len);
            // argv from the copy, which only the kernel writes yet, but no more
            // than were counted: the parent's threads may have made more ends
            // since, and argv has room for those counted. argc is what it finds.
            argc = strings(s, str_at, args.len, argv_at, args.count);
            name_after(s, str_at, args.len);
        }
    } // init leads group 0, its own, as its cleared record says
    s.set(PCB_ENVP, env_at);
    s.set(PCB_A0, argc); // but init's `how`
    s.set(PCB_A1, argv_at);
    s.set(PCB_A2, env_at);
    s.set(PCB_PC, V_USER);
    s.set(PCB_SP, USER_SP - up_to(USER_SP - argv_at, SP_ALIGN));
    s.set(PCB_GP, USER_GP); // programs address their data from gp
    if image != 0 {
        s.lock();
        s.ready(); // a hart waiting for work can run it
        s.unlock();
    }
    s.pid()
}

// How many strings, each ending in a 0, the `n` trytes at `at` in process `p`'s
// memory hold, no more than `most`, or E_FAULT if they are not all there. With
// `argv` not 0 the address of each goes in a word there, in p's memory too.
fn strings(p: Proc, at: Word, n: Word, argv: Word, most: Word) -> Word {
    let mut count = 0;
    let mut last = 0; // the tryte before: after a 0 a string starts
    let mut k = 0;
    while k < n {
        let here = user_at(p, at + k);
        if here == 0 {
            return E_FAULT;
        }
        let left = builtin::min(page_left(at + k), n - k);
        for j in 0..left {
            if last == 0 && count < most {
                if argv != 0 {
                    store(user_at(p, argv + 3 * count), at + k + j);
                }
                count += 1;
            }
            last = load_tryte(here + j);
        }
        k += left;
    }
    count
}

// Name new process `s` after its argv[0], as far as a path goes: the first of the
// `n` trytes at `at` in its memory, which may cross a page.
fn name_after(s: Proc, at: Word, n: Word) {
    let mut name: [Tryte; PATH_MAX + 1] = [0; PATH_MAX + 1]; // it ends in a 0
    // SAFETY: only its address, and `name` outlives its use.
    let to = unsafe { builtin::addr_mut(name[0]) as Word };
    let most = builtin::min(n, PATH_MAX);
    let mut k = 0;
    while k < most {
        let left = builtin::min(page_left(at + k), most - k);
        copy(to + k, user_at(s, at + k), left);
        k += left;
    }
    procinfo::set_name(s, to, PATH_MAX + 1)
}

// The length of the environment block at `envp` in process `p`'s memory, its last
// 0 included: its strings up to the empty one that ends them. E_FAULT for a tryte
// `p` does not have, E_2BIG with no end within ENV_MAX.
fn env_len(p: Proc, envp: Word) -> Word {
    let mut n = 0;
    let mut last = 0; // the tryte before: a 0 first is an empty block
    while n < ENV_MAX {
        let here = user_at(p, envp + n);
        if here == 0 {
            return E_FAULT;
        }
        let left = builtin::min(page_left(envp + n), ENV_MAX - n);
        for k in 0..left {
            let t = load_tryte(here + k);
            if t == 0 && last == 0 {
                return n + k + 1;
            }
            last = t;
        }
        n += left;
    }
    E_2BIG
}

// environ(address): make the block at a1 the caller's environment, as a process's
// children get it: 0, or E_FAULT or E_2BIG, having changed nothing.
pub fn environ(p: Proc) -> Word {
    let own = p.space(); // a thread's environment is its process's
    let envp = p.get(PCB_A1);
    let n = env_len(own, envp);
    if n < 0 {
        return n;
    }
    // Under PROC, as spawn reads it: it measures the block and then copies it,
    // and the pointer changed between the two would give the child a block
    // with no end. Its trytes are the process's own to change, as before.
    lock_proc();
    own.set(PCB_ENVP, envp);
    unlock_proc();
    0
}

// Spawn init, program 0, at boot: whether it started. It has no arguments, so
// where others have argc, in a0, it has `how`: what the boot ROM left in a2, 1
// for single-user (tryst/init).
pub fn init(how: Word) -> bool {
    let image = pages::image(0);
    lock_proc();
    kdata::set_next_slot(kdata::procs_at()); // spawn starts with slot 0
    let r = spawn(None, image.page, image.above, Args { at: 0, len: 0, count: 0 }, how);
    unlock_proc();
    r >= 0
}

// spawn(program): start program image a1 as the caller's child. Its process
// number, or E_NOSLOT, E_NOPROG or E_NOMEM.
pub fn program(p: Proc) -> Word {
    let n = p.get(PCB_A1);
    if n < 0 || n >= kdata::nprog() {
        return E_NOPROG;
    }
    let image = pages::image(n);
    // A thread's are its process's.
    lock_proc();
    let r = spawn(Some(p.space()), image.page, image.above, Args { at: 0, len: 0, count: 0 }, 0);
    unlock_proc();
    r
}

// spawnw(window, for, args, n, uid): start the program file the caller has read
// into its block windows, its first block in window a1 and as many of the next as
// it has windows for in the windows after it. Window a1 must hold one: it starts
// with EXEC_MAGIC, so a text file is refused, as is a window the caller does not
// have. The child gets every page its image takes and what the windows hold of
// it; if that is not the whole image, it waits (ST_LOADING) for the caller to hand
// over the rest with loadw: a1 says how many trytes are still to come, 0 when it
// has started. The new process is the caller's child, or with a2 not FOR_SELF the
// child of process a2, whose call the caller holds: so the file server starts a
// program for the process that asked. Its arguments are the a4 trytes at a3 in the
// parent's memory, read there whoever calls, so the file server passes on its
// client's without copying them (ARG_MAX in include/layout.s).
pub fn file(p: Proc) {
    start(p, false)
}

// spawnas(window, for, args, n, ids): spawnw, but the child runs as the ids of the
// RA_ record at a5 in the caller's memory: a setgid program's group as well as a
// setuid one's user, and real ids for a supervisor starting a daemon as its own
// user. spawnw has no register left for them (include/layout.s, SYS_SPAWNAS).
pub fn file_as(p: Proc) {
    start(p, true)
}

// Either, `as_record` for spawnas: the child's number in a0, or a failure, and the
// trytes of its image still to come in a1. Under PROC throughout: the parent it
// finds (a client's process, which may end) and the child it starts are one step.
fn start(p: Proc, as_record: bool) {
    lock_proc();
    let r = from_windows(p, as_record);
    p.set(PCB_A0, r);
    if r >= 0 {
        let c = Proc::of(r);
        p.set(PCB_A1, c.get(PCB_IMGSIZE) - c.get(PCB_LOADED));
    }
    unlock_proc();
}

fn from_windows(p: Proc, as_record: bool) -> Word {
    let w = p.get(PCB_A1);
    let page = window_page(p.space(), w);
    if page == 0 {
        return E_NOPROG;
    }
    let size = load(page_at(page) + EXEC_SIZE);
    if load(page_at(page) + BLOCK_W0) != EXEC_MAGIC || size < 0 {
        return E_NOPROG;
    }
    // Its pages above the process's own are as many as the leaf table has above
    // entry 0, at most.
    if size > EXEC_LOW + LEAF_HALF * PAGE {
        return E_2BIG;
    }
    let above = if size <= EXEC_LOW { 0 } else { (size - EXEC_LOW + PAGE - 1) / PAGE };

    let to = p.get(PCB_A2);
    let par = if to == FOR_SELF {
        p.space()
    } else {
        match ipc::client_of(p, to) {
            Some(c) => c.space(), // its child, if we hold its call: a thread's process's
            None => return E_NOPROC,
        }
    };
    let at = p.get(PCB_A3);
    let len = p.get(PCB_A4);
    if len < 0 || len > ARG_MAX {
        return E_INVAL;
    }
    let count = strings(par, at, len, 0, ARG_MAX);
    if count < 0 {
        return count;
    }
    // A setuid or setgid program, or a daemon: only root may start one as another
    // user or group. Every id is checked before anything starts, so a bad one
    // cannot leave a child running as the others.
    let ids = if as_record {
        match ids_at(p, p.get(PCB_A5)) {
            Some(ids) => ids,
            None => return E_FAULT,
        }
    } else {
        RunAs { uid: p.get(PCB_A5), gid: KEEP_ID, ruid: KEEP_ID, rgid: KEEP_ID }
    };
    let refused = ids.check(p);
    if refused != 0 {
        return refused;
    }
    let pid = spawn(Some(par), 0, above, Args { at: at, len: len, count: count }, count);
    if pid >= 0 {
        let c = Proc::of(pid);
        ids.give(c);
        c.set(PCB_IMGSIZE, size);
        c.set(PCB_LOADER, p.space().pid());
        c.enter_alone(ST_LOADING);
        load_part(p, c, w, EXEC_HEAD);
    }
    pid
}

// The ids of spawnas's record at `at` in the caller's memory: None when it is not
// aligned or not all there.
fn ids_at(p: Proc, at: Word) -> Option[RunAs] {
    let b = record(p, at, RUNAS)?;
    Some(RunAs {
        uid: load(b.at(RA_UID)),
        gid: load(b.at(RA_GID)),
        ruid: load(b.at(RA_RUID)),
        rgid: load(b.at(RA_RGID)),
    })
}

// Hand process `s` the next trytes of its image, as many as `p` has in its windows
// from window `w` on, past the first `skip`; once it has them all it starts. How
// many it still needs.
fn load_part(p: Proc, s: Proc, w: Word, skip: Word) -> Word {
    debug_assert(proc_held()); // LOADED and LOADER are PROC's
    let mut end = w; // the first window it does not have
    while window_page(p.space(), end) != 0 {
        end += 1;
    }
    let done = s.get(PCB_LOADED);
    let left = s.get(PCB_IMGSIZE) - done;
    let n = builtin::min((end - w) * PAGE - skip, left);
    let at = V_BLOCK - PAGE / 2 + w * PAGE + skip;
    let r = ipc::copy_mem(p, at, s, V_USER - 1 + done, n);
    debug_assert(r == 0);
    s.set(PCB_LOADED, done + n);
    if n == left {
        s.set(PCB_LOADER, 0);
        s.lock();
        s.ready(); // a hart waiting for work can run it
        s.unlock();
    }
    left - n
}

// loadw(pid, window): hand process a1, which the caller's spawnw left waiting for
// the rest of its image, the program file's next trytes: from window a2's first
// on, through the windows after it the caller has. How many it still needs: 0
// once it has them all, and then it has started. E_NOPROC if no such process
// waits for the caller, E_INVAL for a window the caller does not have. With a2
// LOADW_ABANDON the loader gives the process up instead (it cannot finish it: a
// block that fails its sum, a disk error), and it ends, killed, as nobody's child:
// 0. The loader goes on, so nothing else would ever end it. Under PROC, which the
// child's loading, its end and its parent are.
pub fn loadw(p: Proc) -> Word {
    lock_proc();
    let r = loads(p);
    unlock_proc();
    r
}

fn loads(p: Proc) -> Word {
    let pid = p.get(PCB_A1);
    let w = p.get(PCB_A2);
    if !is_pid(pid) {
        return E_NOPROC;
    }
    let s = Proc::of(pid);
    if s.state() != ST_LOADING || s.get(PCB_LOADER) != p.space().pid() {
        return E_NOPROC;
    }
    if w == LOADW_ABANDON {
        // The file server answers the spawn's caller with the error that made it
        // give up, never the child's number, so the caller could not wait for it:
        // left its child, it would be a zombie holding a slot until the caller
        // ends, one for each failed spawn of a long-lived shell or daemon. With no
        // parent, bury frees the slot as soon as it ends.
        s.set(PCB_PARENT, NO_PARENT);
        abandon(s);
        return 0;
    }
    if window_page(p.space(), w) == 0 {
        return E_INVAL;
    }
    load_part(p, s, w, 0)
}

// Process `own` has ended: any process it was loading will never get the rest of
// its image, so it ends too.
pub fn loader_ended(own: Proc) {
    let me = own.pid();
    let mut q = Proc::of(0);
    while q.addr() < Proc::end() {
        if q.state() == ST_LOADING && q.get(PCB_LOADER) == me {
            abandon(q);
        }
        q = q.next();
    }
}

// End process `q`, which waits for an image its loader will never finish: as
// killed, so its parent, if it still has one, hears it ended as any child killed
// before it ran, and its slot and pages go back when it is buried.
fn abandon(q: Proc) {
    debug_assert(proc_held());
    q.set(PCB_LOADER, 0);
    thread::end(q, WAIT_KILLED, SIGKILL)
}
