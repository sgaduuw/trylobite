//! Physical pages and address spaces: the page allocator, spawn,
//! spawnw and spawnas, window, brk, phys, and giving a process's pages
//! back when it ends (release).
//!
//! Free pages are those never handed out, fresh_page up to ram_pages,
//! and a list of those given back, threaded through the pages
//! themselves: each free page's centre word holds the next free page's
//! number. Boot touches no page, so a machine of any size starts at once
//! and costs the emulator only the pages used. Page 0 is the boot page
//! and is never free, so 0 also means "none".

use crate::cred::RunAs;
use crate::down;
use crate::kdata::{self, read, write};
use crate::layout::*;
use crate::mem::{page_at, page_left, pages, span, user_at};
use crate::proc::Proc;
use crate::trytes;
use crate::tryst;
use crate::word::{Word, addr, load, load_at, store};

/// Physical page `page`'s address, as a page table entry holds it less
/// its flags. Every page is below MEM_MAX, so it is worked out in 32
/// bits.
#[inline(always)]
fn phys(page: Word) -> Word {
    pages(page) as Word
}

/// The page a page table entry with `flags` points at.
#[inline(always)]
fn page_of(entry: Word, flags: Word) -> Word {
    ((entry - flags) as i32 / PAGE as i32) as Word
}

/// Physical page `page`'s first tryte, through the direct map.
#[inline(always)]
fn first(page: Word) -> *mut u8 {
    page_at(page).wrapping_offset(-9841)
}

/// Read how much RAM the machine has, as much of it as the direct map
/// reaches, and make the pages after the program images free
/// (page_init, at boot).
#[unsafe(no_mangle)]
pub extern "C" fn rk_page_init() {
    let ram = load_at(addr(V_POWER), POWER_RAM).min(MEM_MAX);
    write::ram_pages(ram);
    let (last, above) = image(read::nprog() as i32 - 1);
    let tables = last + 1 + above as Word;
    let p_free = tables + table_pages();
    if p_free - 1 > ram {
        too_small(ram, p_free - 1);
    }
    write::fresh_page(p_free);
    write::free_count((ram - p_free + 1).max(0)); // pages p_free to ram_pages
    // The process table, then each slot's epoch, then each hart's seen
    // epochs, in pages of their own after the images (kernel/data.s):
    // one run of pages is one run of the direct map. Nothing has written
    // them since reset, which leaves RAM zero (detrytus docs/platform.md),
    // so every slot starts ST_EXITED, free, as when the table was in the
    // image; clearing its 32 pages here would cost boot millions of steps.
    let procs = first(tables) as isize as Word + 1; // the first word's centre
    let epochs = procs + NPROC * PCB_SIZE;
    unsafe {
        store((&raw const kdata::procs_at).cast_mut(), procs);
        store((&raw const kdata::epochs_at).cast_mut(), epochs);
        let seen = epochs + 3 * NPROC;
        store((&raw const kdata::seen_at).cast_mut(), seen);
        let sleep = seen + 3 * NHART * NPROC;
        store((&raw const kdata::sleep_at).cast_mut(), sleep);
        store((&raw const kdata::run_at).cast_mut(), sleep + 3 * NPROC);
    }
}

/// Stop: `ram` pages cannot hold the images and the tables, which run
/// to page `need`. Nothing else could start, so say why and power off
/// with init's code for not starting (kernel/entry.s).
fn too_small(ram: Word, need: Word) -> ! {
    unsafe extern "C" {
        static msg_toosmall: u8;
        static msg_needs: u8;
        /// kernel/sched.s: power off with code a0.
        fn halt(code: Word) -> !;
    }
    crate::console::puts(unsafe { &raw const msg_toosmall });
    crate::console::putn(ram as i32);
    crate::console::puts(unsafe { &raw const msg_needs });
    crate::console::putn(need as i32);
    crate::console::putc(b'\n' as i32);
    unsafe { halt(HALT_NOINIT) }
}

/// Stop: program `n`'s first word says it takes `says` pages, more than
/// an address space holds (or fewer than none). Walking on from it would
/// read wherever the garbage points, so say which image and power off
/// with init's code for not starting.
fn bad_image(n: i32, says: Word) -> ! {
    unsafe extern "C" {
        static msg_badimage: u8;
        static msg_badpages: u8;
        /// kernel/sched.s: power off with code a0.
        fn halt(code: Word) -> !;
    }
    crate::console::puts(unsafe { &raw const msg_badimage });
    crate::console::putn(n);
    crate::console::puts(unsafe { &raw const msg_badpages });
    crate::console::putw(says);
    crate::console::putc(b'\n' as i32);
    unsafe { halt(HALT_NOINIT) }
}

/// The pages the process table, the slots' epochs, the harts' seen
/// epochs, the sleepers' list and the run queue take, together.
const fn table_pages() -> Word {
    let trytes = NPROC * PCB_SIZE + 3 * NPROC + 3 * NHART * NPROC + 2 * 3 * NPROC;
    (trytes + PAGE - 1) / PAGE
}

/// Program `n`'s image, as the build loaded it: its first page, and how
/// many pages it takes above that one. The images lie one after
/// another from P_PROG0, each a page unless its first word says more
/// (IMAGE_PAGES), so they are walked from the first.
fn image(n: i32) -> (Word, i32) {
    let mut page = P_PROG0;
    let mut k = 0;
    loop {
        let says = load_at(page_at(page), IMAGE_PAGES);
        if says < 0 || says > 1 + LEAF_HALF as Word {
            bad_image(k, says); // as fsd.s asserts of its own size
        }
        let above = if says > 1 { (says - 1) as i32 } else { 0 };
        if k >= n {
            return (page, above);
        }
        page += 1 + above as Word;
        k += 1;
    }
}

/// A free page, not cleared: one given back if there is one, else the
/// next never used. For a page about to be overwritten whole; the
/// caller checks free_count first.
pub fn take_page() -> Word {
    let head = read::free_head();
    let page = if head != 0 {
        write::free_head(load(page_at(head))); // unlink it
        head
    } else {
        let page = read::fresh_page();
        write::fresh_page(page + 1);
        page
    };
    write::free_count(read::free_count() - 1);
    page
}

/// take_page for the log's page at boot (log_init in kernel/console.s).
#[unsafe(no_mangle)]
pub extern "C" fn rk_take_page() -> i32 {
    take_page() as i32
}

/// A zeroed free page; the caller checks free_count first.
pub fn alloc_page() -> Word {
    let page = take_page();
    unsafe { core::ptr::write_bytes(first(page), 0, PAGE as usize) };
    page
}

/// Give page `page` back to the free list.
pub fn free_page(page: Word) {
    store(page_at(page), read::free_head()); // link it to the old head
    write::free_head(page);
    write::free_count(read::free_count() + 1);
}

/// Where the next word is, `n` words from `p`: tables are walked with a
/// pointer, as a word's index is 64 bits and costly to work with.
#[inline(always)]
fn words(p: *mut u8, n: i32) -> *mut u8 {
    p.wrapping_offset(3 * n as isize)
}

/// Start a program in a free slot, as a child of process `parent` (or
/// NO_PARENT): with `image` not 0, the program image the build loaded
/// from that page, copied whole, `above` pages more after it; with
/// `image` 0, the program file in the block windows of `caller` from
/// window PCB_A1 on (spawnw has checked its head), whose image takes
/// `above` pages above the process's own: what those windows hold goes
/// in now, and if that is not all of it, the process waits as
/// ST_LOADING for `caller` to hand over the rest (loadw). Its process
/// number, or E_NOSLOT or E_NOMEM.
///
/// Its stack starts as Unix's exec lays one out: its environment, a
/// copy of its parent's, just below USER_SP; below that its arguments,
/// the `args` = (address, trytes, how many strings) block in the
/// parent's memory (spawnw checked it is there), each string ending in
/// a 0; below those a word per argument holding its address and a 0
/// word (argv); and sp below all of it. It starts with a0 = argc, a1 =
/// argv and a2 = the environment.
fn spawn(caller: Proc, parent: Word, image: i32, above: i32, args: (Word, Word, Word)) -> Word {
    // The parent's environment, which the child gets a copy of.
    let env = if parent == NO_PARENT {
        None
    } else {
        let from = Proc::of(parent);
        let envp = from.get(PCB_ENVP);
        match env_len(from, envp) {
            Ok(n) => Some((from, envp, n)),
            Err(e) => return e,
        }
    };
    if down::going() {
        return E_PERM; // init has died: programs only end now
    }
    let Some(s) = free_slot() else {
        return E_NOSLOT;
    };

    // Where its stack starts: the environment (a lone 0 without one),
    // then the arguments and a 0 after the last, then argv.
    let (args_at, nargs, argc) = args;
    let nenv = env.map_or(1, |(_, _, n)| n);
    let env_at = USER_SP - 1 - nenv;
    let str_at = env_at - 1 - nargs;
    let argv_at = (str_at - 2 - 3 * argc).div_euclid(3) * 3;
    let sp = USER_SP - SP_ALIGN * (USER_SP - argv_at + SP_ALIGN - 1).div_euclid(SP_ALIGN);
    let stack = stack_entry(argv_at - 1).map_or(0, |e| -e);
    if stack > -(STACK_LEAF as i32) {
        return E_2BIG; // below where a stack may reach
    }

    // Check memory before taking any.
    if (read::free_count() as i32) < PAGES_PER_PROCESS as i32 + above + stack {
        return E_NOMEM;
    }

    claim(s, s);
    s.set(PCB_PARENT, parent);
    s.set(PCB_FILE, (image == 0) as Word); // a program file may not drive a device
    if parent >= 0 {
        let par = Proc::of(parent);
        tryst::desc_inherit(s, par); // its parent's descriptors
        crate::cred::inherit(s, par); // its user and groups
        tryst::inherit(s, par); // its group, and what it ignores and blocks
    } // init leads group 0, its own, as its cleared record says

    let root = alloc_page();
    s.set(PCB_ROOTPG, root);
    let mid = alloc_page();
    s.set(PCB_MIDPG, mid);
    let leaf = alloc_page();
    s.set(PCB_LEAFPG, leaf);
    let user = if image != 0 {
        let user = take_page(); // copied over whole: no need to clear it
        unsafe { core::ptr::copy_nonoverlapping(first(image as Word), first(user), PAGE as usize) };
        user
    } else {
        alloc_page() // zeroed: copy_mem fills in the image
    };
    s.set(PCB_USERPG, user);

    // Root entry 0: the mid table.
    store(page_at(root), phys(mid) + PTE_PTR);
    // Mid entries: -16 to -1 the direct map, 0 the kernel, +1 the process.
    let m = page_at(mid);
    let mut at = words(m, -(DMAP_SUPERS as i32));
    let mut e = DMAP_PTE;
    while at < m {
        store(at, e);
        e += SUPER;
        at = words(at, 1);
    }
    store(m, KLEAF_PTR);
    store(words(m, 1), phys(leaf) + PTE_PTR);
    // Leaf entry 0: the process's page, at V_USER; entries 1 on its
    // image's pages above it, if any.
    let mut entry = page_at(leaf);
    store(entry, phys(user) + USER_FLAGS);
    for k in 0..above {
        let page = if image != 0 {
            let page = take_page(); // copied over whole, as the first
            let from = first(image as Word + 1 + k as Word);
            unsafe { core::ptr::copy_nonoverlapping(from, first(page), PAGE as usize) };
            page
        } else {
            alloc_page()
        };
        entry = words(entry, 1);
        store(entry, phys(page) + USER_FLAGS);
    }
    s.set(PCB_IMAGE, 1 + above as Word);
    s.set(PCB_MAPPED, 1 + above as Word);

    // Its stack's first pages, and what starts on them.
    grow_stack(s, -stack);
    if let Some((from, envp, n)) = env {
        tryst::copy_mem(from, envp, s, env_at, n); // env_len found it all there
    }
    s.set(PCB_ENVP, env_at); // all 0 without one: an empty environment
    if argc > 0 {
        let from = Proc::of(parent);
        tryst::copy_mem(from, args_at, s, str_at, nargs); // spawnw found it all there
        // A word for each string: where it starts.
        let mut word = argv_at;
        let mut starts = true;
        each_tryte(s, str_at, nargs, |k, t| {
            if starts {
                store(user_at(s, word), str_at + k);
                word += 3;
            }
            starts = t == 0;
        });
        // Named after argv[0], as far as a path goes.
        let mut name = [0u8; PATH_MAX as usize + 1];
        let n = nargs.min(PATH_MAX);
        each_tryte(s, str_at, n, |k, t| name[k as usize] = t);
        // SAFETY: `name` ends in a 0, and outlives the call.
        unsafe { tryst::set_name(s, name.as_ptr()) };
    }
    s.set(PCB_A0, argc);
    s.set(PCB_A1, argv_at);
    s.set(PCB_A2, env_at);

    s.set(PCB_PTBR, ptbr(root, s));
    s.set(PCB_PC, V_USER);
    s.set(0, sp);
    s.set(PCB_GP, USER_GP); // programs address their data from gp

    if image == 0 {
        // Its image, from the caller's windows: as much as they hold.
        let w = caller.get(PCB_A1); // the first window
        let head = page_at(window_page(caller.space(), w));
        s.set(PCB_IMGSIZE, load_at(head, EXEC_SIZE));
        s.set(PCB_LOADER, caller.space().pid());
        s.set(PCB_STATE, ST_LOADING);
        let from = pages(w) as Word + V_BLOCK + EXEC_IMAGE - 1;
        load_part(caller, s, from, window_trytes(caller, w) - EXEC_HEAD);
        return s.pid();
    }
    s.ready(); // a hart waiting for work can run it
    s.pid()
}

/// Window `w`'s page in process `sp`'s leaf table, 0 for none (or no
/// such window).
fn window_page(sp: Proc, w: Word) -> Word {
    if w < 0 || w >= NWIN {
        return 0;
    }
    let entry = load(words(page_at(sp.get(PCB_LEAFPG)), w as i32 - LEAF_HALF as i32));
    if entry == 0 { 0 } else { page_of(entry, USER_FLAGS) }
}

/// The trytes the windows of `p` hold from window `w` on, to the first
/// it does not have.
fn window_trytes(p: Proc, w: Word) -> Word {
    let sp = p.space();
    let mut k = w;
    while window_page(sp, k) != 0 {
        k += 1;
    }
    pages(k - w) as Word
}

/// Copy the next part of loading process `s`'s image, at most `n`
/// trytes of what remains, from address `from` in the memory of
/// `loader`; once it has the whole image it starts. How many trytes it
/// still needs.
fn load_part(loader: Proc, s: Proc, from: Word, n: Word) -> Word {
    let done = s.get(PCB_LOADED);
    let n = n.min(s.get(PCB_IMGSIZE) - done);
    tryst::copy_mem(loader, from, s, V_USER - 1 + done, n);
    let done = done + n;
    s.set(PCB_LOADED, done);
    let left = s.get(PCB_IMGSIZE) - done;
    if left == 0 {
        s.set(PCB_LOADER, 0);
        s.ready(); // a hart waiting for work can run it
    }
    left
}

/// The length of the environment block at `envp` in process `p`'s
/// memory, its last 0 included: its strings up to the empty one that
/// ends them. E_FAULT for a tryte `p` does not have, E_2BIG with no end
/// within ENV_MAX.
fn env_len(p: Proc, envp: Word) -> Result<Word, Word> {
    let mut n = 0;
    let mut at = core::ptr::null_mut();
    let mut left = 0; // trytes from `at` to its page's end
    let mut last = 1; // the tryte before; not 0, so a 0 first ends it
    while n < ENV_MAX {
        if left == 0 {
            at = user_at(p, envp + n);
            if at.is_null() {
                return Err(E_FAULT);
            }
            left = page_left(envp + n);
        }
        let t = trytes::get(at);
        n += 1;
        if t == 0 && (last == 0 || n == 1) {
            return Ok(n);
        }
        last = t;
        at = at.wrapping_offset(1);
        left -= 1;
    }
    Err(E_2BIG)
}

/// environ(address): make the block at a1 the caller's environment, as
/// a process's children get it (spawn): 0, or E_FAULT or E_2BIG, having
/// changed nothing.
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_environ(p: *mut u8) {
    let p = Proc(p);
    let sp = p.space(); // a thread's environment is its process's
    let envp = p.get(PCB_A1);
    let r = match env_len(sp, envp) {
        Ok(_) => {
            sp.set(PCB_ENVP, envp);
            0
        }
        Err(e) => e,
    };
    p.set(PCB_A0, r);
}

/// A free slot of the process table, starting after the last one handed
/// out, so a process number is not reused until the table wraps: a
/// message meant for a process that just exited should not reach a new
/// one. None when every slot is taken.
pub fn free_slot() -> Option<Proc> {
    let (base, end) = Proc::bounds();
    let mut s = addr(read::next_slot());
    let mut n = NPROC as i32;
    loop {
        if s >= end {
            s = base; // wrap around
        }
        if Proc(s).is(ST_EXITED) {
            return Some(Proc(s));
        }
        s = s.wrapping_offset(PCB_SIZE as isize);
        n -= 1;
        if n == 0 {
            return None;
        }
    }
}

/// Make free slot `s` a new tenant's, in the address space of process
/// `space` (`s` itself for a process): a zeroed record, whose
/// translations no hart holds yet. The next free_slot
/// looks after it.
pub fn claim(s: Proc, space: Proc) {
    crate::tryst::unlist(s); // its last tenant may still be on the lists
    unsafe { core::ptr::write_bytes(s.at(-1), 0, PCB_SIZE as usize) };
    s.set(PCB_SPACE, space.pid()); // before anything reaches its descriptors
    // The slot's last tenant had this ASID: a new epoch makes each hart
    // drop its translations before running the new one (see resume).
    let epoch = words(kdata::epochs_base(), s.pid() as i32);
    store(epoch, load(epoch) + 1);
    write::next_slot(s.at(PCB_SIZE) as isize as Word);
}

/// The record of a new thread of process `sp`, a free slot in its address
/// space, or null when every slot is taken (thread.tst, start).
#[unsafe(no_mangle)]
pub extern "C" fn rk_new_thread(sp: *mut u8) -> *mut u8 {
    let sp = Proc(sp);
    let Some(t) = free_slot() else {
        return core::ptr::null_mut();
    };
    claim(t, sp);
    t.set(PCB_PTBR, ptbr(sp.get(PCB_ROOTPG), t));
    t.0
}

/// The page table base for slot `s` in the address space whose root
/// table is page `root`: its ASID is its slot plus 1, mode +.
pub fn ptbr(root: Word, s: Proc) -> Word {
    phys(root) + (3 * s.pid() as i32 + 4) as Word
}

/// Spawn init, program 0, at boot (kernel/entry.s): 1 if it started. It
/// has no arguments, so where others have argc, in a0, it has `how`: what
/// the boot ROM left in a2, 1 for single-user (tryst/init).
#[unsafe(no_mangle)]
pub extern "C" fn rk_spawn_init(how: i32) -> i32 {
    write::next_slot(kdata::procs_base() as isize as Word); // spawn starts with slot 0
    let none = Proc(core::ptr::null_mut());
    let (page, above) = image(0);
    let pid = spawn(none, NO_PARENT, page as i32, above, (0, 0, 0));
    if pid < 0 {
        return 0;
    }
    Proc::of(pid).set(PCB_A0, Word::from(how));
    1
}

/// spawn(program): start program image a1 as the caller's child. Its
/// process number, or E_NOSLOT, E_NOPROG or E_NOMEM.
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_spawn(p: *mut u8) {
    let p = Proc(p);
    let n = p.get(PCB_A1);
    let r = if n < 0 || n >= read::nprog() {
        E_NOPROG
    } else {
        let (page, above) = image(n as i32);
        spawn(p, p.space().pid(), page as i32, above, (0, 0, 0)) // a thread's are its process's
    };
    p.set(PCB_A0, r);
}

/// spawnw(window, for, args, n): start the program file the caller has
/// read into its block windows, its first block in window a1 and as
/// many of the next as it has windows for in the windows after it.
/// Window a1 must hold one: it starts with EXEC_MAGIC, so a text file
/// is refused, as is a window the caller does not have. The child gets
/// every page its image takes and what the windows hold of it; if that
/// is not the whole image, it waits (ST_LOADING) for the caller to hand
/// over the rest with loadw: a1 says how many trytes are still to come,
/// 0 when it has started. The new process is the caller's child, or
/// with a2 not FOR_SELF the child of process a2, whose call the caller
/// holds: so the file server starts a program for the process that
/// asked. Its arguments are the a4 trytes at a3 in the parent's memory,
/// read there whoever calls, so the file server passes on its client's
/// without copying them (ARG_MAX in include/layout.s).
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_spawnw(p: *mut u8) {
    let p = Proc(p);
    let ids = RunAs {
        uid: p.get(PCB_A5),
        gid: KEEP_ID,
        ruid: KEEP_ID,
        rgid: KEEP_ID,
    };
    let r = spawn_file(p, Ok(ids));
    started(p, r);
}

/// spawnas(window, for, args, n, ids): spawnw, but the child runs as the
/// ids of the RA_ record at a5 in the caller's memory: a setgid
/// program's group as well as a setuid one's user, and real ids for a
/// supervisor starting a daemon as its own user. spawnw has no register
/// left for them (include/layout.s, SYS_SPAWNAS).
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_spawnas(p: *mut u8) {
    let p = Proc(p);
    let r = spawn_file(p, run_as_record(p));
    started(p, r);
}

/// spawnw's and spawnas' results: the child's number in a0, or a
/// failure, and the trytes of its image still to come in a1.
fn started(p: Proc, r: Word) {
    p.set(PCB_A0, r);
    if r >= 0 {
        let c = Proc::of(r);
        p.set(PCB_A1, c.get(PCB_IMGSIZE) - c.get(PCB_LOADED)); // still to come
    }
}

/// The ids of spawnas' record at a5, read as getcred writes its buffer;
/// E_FAULT when it is not aligned or not all the caller's. spawn_file
/// reports that only after the arguments' errors, so spawnw's keep
/// their order.
fn run_as_record(p: Proc) -> Result<RunAs, Word> {
    let at = p.get(PCB_A5);
    if at % 3 != 0 {
        return Err(E_FAULT); // words must be aligned
    }
    let Some(b) = span(p, at, RA_UID - 1, RUNAS) else {
        return Err(E_FAULT);
    };
    Ok(RunAs {
        uid: load(b.at(RA_UID)),
        gid: load(b.at(RA_GID)),
        ruid: load(b.at(RA_RUID)),
        rgid: load(b.at(RA_RGID)),
    })
}

/// Start the program file in the caller's windows (spawnw), as `ids`,
/// each KEEP_ID to leave the parent's; or `ids`' failure, once the
/// arguments have passed.
fn spawn_file(p: Proc, ids: Result<RunAs, Word>) -> Word {
    let w = p.get(PCB_A1);
    let page = window_page(p.space(), w);
    if page == 0 {
        return E_NOPROG;
    }
    let head = page_at(page);
    let size = load_at(head, EXEC_SIZE);
    if load_at(head, BLOCK_W0) != EXEC_MAGIC || size < 0 {
        return E_NOPROG;
    }
    // The pages its image takes above the process's own: as many as the
    // leaf table has above entry 0, at most.
    let above = if size <= EXEC_LOW { 0 } else { (size - EXEC_LOW + PAGE - 1) / PAGE };
    if above > LEAF_HALF {
        return E_2BIG;
    }
    let above = above as i32;

    let to = p.get(PCB_A2);
    let (parent, pid) = if to == FOR_SELF {
        (p.space(), p.space().pid())
    } else {
        match tryst::client_of(p, to) {
            // Its child, if we hold its call: a thread's process's.
            Some(c) => (c.space(), c.space().pid()),
            None => return E_NOPROC,
        }
    };
    // The arguments must all be there; count the strings.
    let (args, n) = (p.get(PCB_A3), p.get(PCB_A4));
    if n < 0 || n > ARG_MAX {
        return E_INVAL;
    }
    let mut argc = 0;
    let mut starts = true;
    let there = each_tryte(parent, args, n, |_, t| {
        argc += starts as Word;
        starts = t == 0;
    });
    if !there {
        return E_FAULT;
    }
    // A setuid or setgid program, or a daemon: only root may start one
    // as another user or group. Every id is checked before anything
    // starts, so a bad one cannot leave a child running as the others.
    let ids = match ids {
        Ok(ids) => ids,
        Err(e) => return e,
    };
    for id in ids.all() {
        if id != KEEP_ID && (id < 0 || !crate::cred::is_root(p)) {
            return if id < 0 { E_INVAL } else { E_PERM };
        }
    }
    let child = spawn(p, pid, 0, above, (args, n, argc));
    if child >= 0 {
        crate::cred::run_as(Proc::of(child), ids);
    }
    child
}

/// loadw(pid, window): hand process a1, which the caller's spawnw left
/// waiting for the rest of its image, the program file's next trytes:
/// from window a2's first on, through the windows after it the caller
/// has. How many it still needs: 0 once it has them all, and then it
/// has started. E_NOPROC if no such process waits for the caller,
/// E_INVAL for a window the caller does not have. With a2
/// LOADW_ABANDON the loader gives the process up instead (it cannot
/// finish it: a block that fails its sum, a disk error), and it ends,
/// killed, as nobody's child: 0. The loader goes on, so nothing else
/// would ever end it.
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_loadw(p: *mut u8) {
    let p = Proc(p);
    let pid = p.get(PCB_A1);
    let w = p.get(PCB_A2);
    let r = if pid < 0 || pid >= NPROC {
        E_NOPROC
    } else {
        let s = Proc::of(pid);
        if !s.is(ST_LOADING) || s.get(PCB_LOADER) != p.space().pid() {
            E_NOPROC
        } else if w == LOADW_ABANDON {
            // The file server answers the spawn's caller with the error
            // that made it give up, never the child's number, so the
            // caller could not wait for it: left its child, it would be
            // a zombie holding a slot until the caller ends, one for
            // each failed spawn of a long-lived shell or daemon. With no
            // parent, bury frees the slot as soon as it ends.
            s.set(PCB_PARENT, NO_PARENT);
            abandon(s);
            0
        } else if window_page(p.space(), w) == 0 {
            E_INVAL
        } else {
            let from = pages(w) as Word + V_BLOCK - 9841;
            load_part(p, s, from, window_trytes(p, w))
        }
    };
    p.set(PCB_A0, r);
}

/// Process `sp` has ended: any process it was loading (spawnw, loadw)
/// will never get the rest of its image, so it ends too, as killed.
#[unsafe(no_mangle)]
pub extern "C" fn rk_loader_ended(sp: *mut u8) {
    let me = Proc(sp).pid();
    for q in Proc::table() {
        if q.is(ST_LOADING) && q.get(PCB_LOADER) == me {
            abandon(q);
        }
    }
}

/// End process `q`, which waits for an image its loader will never
/// finish: as killed, so its parent, if it still has one (loadw's
/// LOADW_ABANDON leaves it none), hears it ended as any child killed
/// before it ran, and its slot and pages go back when it is buried.
fn abandon(q: Proc) {
    q.set(PCB_LOADER, 0);
    tryst::kill(q);
}

/// Call `f` with each of the `n` trytes at `a` in process `p`'s memory
/// and its index, a page at a time: false, having stopped, at one it
/// does not have.
fn each_tryte(p: Proc, a: Word, n: Word, mut f: impl FnMut(Word, u8)) -> bool {
    let mut k = 0;
    while k < n {
        let at = user_at(p, a + k);
        if at.is_null() {
            return false;
        }
        let left = page_left(a + k).min(n - k);
        let mut j = 0;
        while j < left {
            f(k + j, trytes::get(at.wrapping_offset(j as isize)));
            j += 1;
        }
        k += left;
    }
    true
}

/// The leaf entry of address `a` if it lies in the stack's reach below
/// the process's own page (-1 down to STACK_LEAF); Some of a value below
/// STACK_LEAF for one further down still, None for any other address.
pub fn stack_entry(a: Word) -> Option<i32> {
    let below = V_USER - 9841 - a; // trytes below its own page's first, 1 on
    if below <= 0 || a < USER_LOW {
        return None;
    }
    Some(-((below + PAGE - 1) / PAGE) as i32)
}

/// Map process `sp`'s stack down to leaf entry `e` (negative), zeroed
/// pages from below the lowest it has; true if it reaches there now,
/// false past STACK_LEAF or out of memory.
pub fn grow_stack(sp: Proc, e: i32) -> bool {
    let have = sp.get(PCB_STACK) as i32;
    let need = -e;
    if need <= have {
        return true;
    }
    if e < STACK_LEAF as i32 || (read::free_count() as i32) < need - have {
        return false;
    }
    let leaf = page_at(sp.get(PCB_LEAFPG));
    let mut k = have;
    while k < need {
        k += 1;
        let page = alloc_page();
        store(words(leaf, -k), phys(page) + USER_FLAGS);
    }
    sp.set(PCB_STACK, need as Word);
    sp.set(PCB_MAPPED, sp.get(PCB_MAPPED) + (need - have) as Word);
    true
}

/// grow_stack for the Tryst (mem.tst): process `p`'s stack reaches `pages`
/// pages below its own page now, 1, or it cannot, 0.
#[unsafe(no_mangle)]
pub extern "C" fn rk_grow_stack(p: *mut u8, pages: i32) -> i32 {
    if grow_stack(Proc(p), -pages) { 1 } else { 0 }
}

/// A fault (kernel/trap.s, on_fault): a load or store into a page of
/// the stack's reach it does not have yet maps the pages down to there,
/// and a division by zero the thread catches runs its SIGFPE handler
/// (signal.tst, fault); either way it goes on (1). Anything else ends
/// the process (0).
#[unsafe(no_mangle)]
pub extern "C" fn rk_fault(p: *mut u8, cause: i32, a: i32) -> i32 {
    let cause = Word::from(cause);
    if cause == CAUSE_DIV_ZERO {
        return tryst::sigfpe(Proc(p));
    }
    let sp = Proc(p).space();
    if cause != CAUSE_LOAD_PAGE && cause != CAUSE_STORE_PAGE {
        return 0;
    }
    match stack_entry(a as Word) {
        Some(e) if -e > sp.get(PCB_STACK) as i32 => grow_stack(sp, e) as i32,
        _ => 0,
    }
}

/// window(k): give the caller block window a1, a zeroed page at V_BLOCK
/// + PAGE * a1 (leaf entry a1 - LEAF_HALF), unless it has one there
/// already.
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_window(p: *mut u8) {
    let p = Proc(p);
    let k = p.get(PCB_A1);
    let sp = p.space(); // a thread's windows are its process's
    let r = if k < 0 || k >= NWIN {
        E_INVAL
    } else if window_page(sp, k) != 0 {
        0
    } else if read::free_count() == 0 {
        E_NOMEM
    } else {
        let page = alloc_page();
        let entry = words(page_at(sp.get(PCB_LEAFPG)), k as i32 - LEAF_HALF as i32);
        store(entry, phys(page) + USER_FLAGS);
        sp.set(PCB_MAPPED, sp.get(PCB_MAPPED) + 1);
        0
    };
    p.set(PCB_A0, r);
}

/// Where process `p`'s heap starts: the first tryte of the page after
/// its image's last (leaf entry PCB_IMAGE).
fn heap_start(p: Proc) -> Word {
    V_USER + pages(p.get(PCB_IMAGE)) as Word - 9841
}

/// brk(end): make the caller's heap reach end, a page at a time from
/// its start, the page after its image (leaf entries PCB_IMAGE on), and
/// give back the break. It never shrinks: an end inside it, or
/// BRK_QUERY, only asks. All the pages it needs, or none.
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_brk(p: *mut u8) {
    let p = Proc(p);
    let r = brk(p.space(), p.get(PCB_A1)); // a thread's heap is its process's
    p.set(PCB_A0, r);
}

fn brk(p: Proc, end: Word) -> Word {
    // Pages and trytes of heap, within an i32: below 3^17.
    let start = heap_start(p);
    let mut have = p.get(PCB_HEAP) as i32;
    if end != BRK_QUERY {
        let off = end - start; // trytes from the heap's start
        if off < 0 || end > USER_TOP {
            return E_INVAL;
        }
        let need = (off as i32 + PAGE as i32 - 1) / PAGE as i32;
        if need > have {
            if (read::free_count() as i32) < need - have {
                return E_NOMEM;
            }
            let first_entry = p.get(PCB_IMAGE) as i32;
            let mut entry = words(page_at(p.get(PCB_LEAFPG)), first_entry + have);
            p.set(PCB_MAPPED, p.get(PCB_MAPPED) + (need - have) as Word);
            while have < need {
                let page = alloc_page(); // zeroed, as a new page should be
                store(entry, phys(page) + USER_FLAGS);
                entry = words(entry, 1);
                have += 1;
            }
            p.set(PCB_HEAP, have as Word);
        }
    }
    phys(have as Word) + start // the break
}

/// phys(address): the physical address of the caller's address a1,
/// which only a driver needs: to give a device memory to move to or
/// from.
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_phys(p: *mut u8) {
    let p = Proc(p);
    let r = if tryst::drives_any(p) == 0 {
        E_PERM
    } else {
        let at = user_at(p, p.get(PCB_A1));
        if at.is_null() {
            E_FAULT
        } else {
            at as isize as Word - DMAP
        }
    };
    p.set(PCB_A0, r);
}

/// Process or thread `p` has ended (release in kernel/syscall.s, which
/// left its address space first: freeing a page writes the free-list
/// link into its centre word, which in a root table is entry 0, and done
/// while that table is live the next walk would read garbage). Its saved
/// a0 and a1 say how. Unless it is a thread ending alone (thread_exit),
/// its whole process ends: every thread goes first (thread.tst, end), and
/// the pages go back once the last has, the process then buried for its
/// parent's wait; until then the process waits as ST_DYING.
#[unsafe(no_mangle)]
pub extern "C" fn rk_release(p: *mut u8) {
    let p = Proc(p);
    let sp = p.space();
    if p.get(PCB_TEXIT) == 0 {
        tryst::ends(p);
    }
    if p != sp {
        tryst::bury_thread(p);
        if !sp.is(ST_DYING) || sp.get(PCB_THREADS) != 0 {
            return;
        }
    } else if sp.get(PCB_THREADS) != 0 {
        sp.set(PCB_STATE, ST_DYING); // its last thread frees it
        return;
    }
    tryst::drv_ended(sp); // its devices let go of its pages
    free_space(sp);
    if sp.pid() == 0 && sp.get(PCB_HOW) != WAIT_EXITED {
        down::begin(); // init: nobody can start it again
    }
    tryst::bury(sp);
    down::step(false); // if init has: this may be the one it waits for
}

/// Give back the pages of process `p`, whose address space no hart uses:
/// its image's and its heap's, leaf entries 0 on, and its block
/// windows', from -LEAF_HALF; the leaf table says which they are.
fn free_space(p: Proc) {
    let leaf = page_at(p.get(PCB_LEAFPG));
    let mut entry = leaf;
    for _ in 0..(p.get(PCB_IMAGE) + p.get(PCB_HEAP)) as i32 {
        free_page(page_of(load(entry), USER_FLAGS));
        entry = words(entry, 1);
    }
    let mut entry = words(leaf, -1);
    for _ in 0..p.get(PCB_STACK) as i32 {
        free_page(page_of(load(entry), USER_FLAGS));
        entry = words(entry, -1);
    }
    let mut entry = words(leaf, -(LEAF_HALF as i32));
    for _ in 0..NWIN as i32 {
        let e = load(entry);
        if e != 0 {
            free_page(page_of(e, USER_FLAGS));
        }
        entry = words(entry, 1);
    }
    free_page(p.get(PCB_ROOTPG));
    free_page(p.get(PCB_MIDPG));
    free_page(p.get(PCB_LEAFPG));
}
