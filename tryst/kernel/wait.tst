// Processes ending and their parents waiting: wait, kill, and burying a
// process once release has freed its pages. Exit codes outlive their process
// in its record, which stays as ST_ZOMBIE until its parent waits for it. How a
// process ended is kept in its saved a0 (WAIT_EXITED or WAIT_FAULTED) and a1
// (the code or the cause): the very registers its parent's wait returns.

use console::putc;
use console::putn;
use console::puts;
use cred;
use desc;
use devices;
use down;
use ipc;
use jobs;
use kdata;
use layout::CAUSE_DIV_ZERO;
use layout::CAUSE_ILLEGAL;
use layout::E_INVAL;
use layout::E_NOCHILD;
use layout::E_NOPROC;
use layout::E_PERM;
use layout::FOR_SELF;
use layout::KILL_ANY;
use layout::KILL_ENDED;
use layout::NO_PARENT;
use layout::NSIG;
use layout::NSRC;
use layout::PCB_A0;
use layout::PCB_A1;
use layout::PCB_A2;
use layout::PCB_A3;
use layout::PCB_CALLERS;
use layout::PCB_CODE;
use layout::PCB_ENDING;
use layout::PCB_GONE;
use layout::PCB_HOW;
use layout::PCB_PARENT;
use layout::PCB_PINNED;
use layout::PCB_SPACE;
use layout::PCB_STOP;
use layout::PCB_STOPWAIT;
use layout::PCB_TEXIT;
use layout::PCB_THREADS;
use layout::SIGCHLD;
use layout::ST_DYING;
use layout::ST_EXITED;
use layout::ST_WAIT;
use layout::ST_ZOMBIE;
use layout::WAIT_EXITED;
use layout::WAIT_FAULTED;
use layout::WAIT_STOPPED;
use layout::WAIT_UNTRACED;
use names;
use proc::Proc;
use proc::is_pid;
use proc::lock_proc;
use proc::proc_held;
use proc::unlock_proc;
use signal;
use space;
use spawn;
use thread;

// Process `pid` if it is a child of process `parent`, ended or not; None is
// E_NOCHILD.
pub fn child(pid: Word, parent: Word) -> Option[Proc] {
    if !is_pid(pid) {
        return None;
    }
    let c = Proc::of(pid);
    // A free slot is nobody's child.
    if c.state() != ST_EXITED && c.get(PCB_PARENT) == parent { Some(c) } else { None }
}

// wait(pid): how child pid ended, in a0 and a1, or block until it has: whether
// it does. Its bury then hands over a0 and a1. Under PROC, as is bury: the test
// and the sleep are one step against it (design 5.1).
pub fn wait(p: Proc) -> bool {
    lock_proc();
    let r = waits(p);
    unlock_proc();
    r
}

fn waits(p: Proc) -> bool {
    debug_assert(proc_held()); // PARENT, the child's
    match child(p.get(PCB_A1), p.space().pid()) {
        Some(c) => {
            // c's state, which its bury sets under c's lock, and p's own.
            p.lock_with(c);
            let sleeps = c.state() != ST_ZOMBIE;
            if sleeps {
                p.enter(ST_WAIT);
                signal::interrupt_sleeper(p);
            } else {
                hand_over(c, p); // it has ended: reap it
            }
            p.unlock_with(c);
            return sleeps;
        }
        None => p.set(PCB_A0, E_NOCHILD),
    }
    false
}

// Hand how `c` ended to `p`, which waits for it: its slot is free. The caller
// holds both locks.
fn hand_over(c: Proc, p: Proc) {
    p.set(PCB_A0, c.get(PCB_A0));
    p.set(PCB_A1, c.get(PCB_A1));
    c.enter(ST_EXITED);
}

// waitpid(pid, options): wait, but with WAIT_UNTRACED also come back when the
// child stops, once for each stop (jobs::stopped hands it to a parent already
// waiting). As wait, whether it blocks; under PROC, which STOPWAIT is.
pub fn waitpid(p: Proc) -> bool {
    lock_proc();
    let r = waitpids(p);
    unlock_proc();
    r
}

fn waitpids(p: Proc) -> bool {
    let opts = p.get(PCB_A2);
    if opts != 0 && opts != WAIT_UNTRACED {
        p.set(PCB_A0, E_INVAL);
        return false;
    }
    if opts == WAIT_UNTRACED {
        if let Some(c) = child(p.get(PCB_A1), p.space().pid()) {
            if c.state() != ST_ZOMBIE && c.get(PCB_STOP) != 0 && c.get(PCB_STOPWAIT) != 0 {
                c.set(PCB_STOPWAIT, 0);
                p.set(PCB_A0, WAIT_STOPPED);
                p.set(PCB_A1, c.get(PCB_STOP));
                return false;
            }
        }
    }
    waits(p)
}

// kill(pid, for, sig): send signal sig to pid, a child of the caller, or with
// for not FOR_SELF a child of process for (signal.tst says what it
// does there). One that ends goes the next time the kernel would run it, which
// for one running on another hart is its next trap, within a timer slice; its
// parent's wait then reports WAIT_KILLED and the signal. A child that has ended
// already gives KILL_ENDED instead, and one that goes on (it catches, ignores
// or blocks the signal) KILL_CAUGHT, so the console server can tell what a
// Ctrl-C did. Only a driver may signal on another's behalf: the console server,
// which sends the console's foreground process SIGINT at Ctrl-C with the
// authority of the process that gave it the console. A driver is trusted with
// more than that already, since its device can write any page. With KILL_ANY,
// any process but init (bin/kill). Signal 0 only checks that the process is
// there. Under PROC, so the process found is the one signalled: not buried, its
// slot another's, in between.
pub fn kill(p: Proc) -> Word {
    lock_proc();
    let r = kills(p);
    unlock_proc();
    r
}

fn kills(p: Proc) -> Word {
    debug_assert(proc_held());
    let pid = p.get(PCB_A1);
    let on_behalf = p.get(PCB_A2);
    let sig = p.get(PCB_A3);
    if sig < 0 || sig >= NSIG {
        return E_INVAL;
    }
    if on_behalf == KILL_ANY {
        let q = match Proc::alive(pid) {
            Some(q) => q,
            None => return E_NOPROC,
        };
        // Init, which the rest needs, or a thread of it; or another user's.
        if q.space() == Proc::of(0) || !cred::may_signal(p, q) {
            return E_PERM;
        }
        return send(q, sig);
    }
    let parent = if on_behalf == FOR_SELF {
        p.space().pid() // a thread's children are its process's
    } else {
        if !drives_any(p) {
            return E_PERM;
        }
        on_behalf
    };
    match child(pid, parent) {
        Some(c) => if c.state() == ST_ZOMBIE { KILL_ENDED } else { send(c, sig) },
        None => E_NOCHILD,
    }
}

// Signal `sig` to the process of `q`, which has not ended; a thread's number
// reaches its whole process.
fn send(q: Proc, sig: Word) -> Word {
    if sig == 0 { 0 } else { signal::post_held(q.space(), sig) }
}

// Whether process `p` drives a device.
pub fn drives_any(p: Proc) -> bool {
    for src in 1..NSRC + 1 {
        if kdata::driver(src) == p.addr() {
            return true;
        }
    }
    false
}

// Process or thread `p` has ended, as its saved a0 and a1 say (release in
// kernel/syscall.s, which left its address space first). Unless it is a thread
// ending alone (thread_exit), its whole process ends: every thread goes first
// (thread::end), and the pages go back once the last has, the process then buried;
// until then it waits as ST_DYING. All under PROC; the shutdown's step after, as it
// takes PROC itself.
pub fn release(p: Proc) {
    // A pinned thread ends only once its server's copy unpins it (ipc.tst).
    debug_assert(p.get(PCB_PINNED) == 0);
    lock_proc();
    let buried = releases(p);
    unlock_proc();
    if buried {
        // If init has died: this may be the one the shutdown waits for.
        down::step();
    }
}

// release's work, under PROC: whether a process was buried.
fn releases(p: Proc) -> bool {
    let own = p.space();
    if p.get(PCB_TEXIT) == 0 {
        if own.get(PCB_ENDING) == 0 {
            // This exit or fault is how its process ends: a kill or another
            // thread's end may have come first since it began (C4c3), and
            // then it is that one's to report, not this.
            report(p);
        } else if p == own {
            thread::say_killed(own); // its on_kill will not come
        }
        thread::end(own, p.get(PCB_A0), p.get(PCB_A1));
    }
    if p != own {
        thread::bury(p);
        if own.state() != ST_DYING || own.get(PCB_THREADS) != 0 {
            return false;
        }
    } else if own.get(PCB_THREADS) != 0 {
        own.enter_alone(ST_DYING); // its last thread frees it
        return false;
    }
    debug_assert(own.get(PCB_THREADS) == 0); // none runs on in what goes back
    devices::ended(own); // its devices let go of its pages
    space::free(own);
    if own.pid() == 0 && own.get(PCB_HOW) != WAIT_EXITED {
        // Init: nobody can start it again.
        down::begin();
    }
    bury(own);
    true
}

// What ends thread `p`'s process: an exit, with its code, or a fault, with its
// cause and its tval (kernel/trap.s, on_fault), the instruction word for these
// two causes (0 for a privileged one), else an address (detrytus isa.md 6.1,
// 7.1, 9.6).
fn report(p: Proc) {
    puts("trylobite: process ");
    if p.get(PCB_A0) == WAIT_EXITED {
        putn(p.space().pid()); // from any thread, its process ends
        puts(" exited with code ");
        putn(p.get(PCB_A1));
    } else {
        debug_assert(p.get(PCB_A0) == WAIT_FAULTED);
        let cause = p.get(PCB_A1);
        putn(p.pid()); // the thread's, as it faulted
        puts(" faulted, cause ");
        putn(cause);
        if cause == CAUSE_ILLEGAL || cause == CAUSE_DIV_ZERO {
            puts(" instruction ");
        } else {
            puts(" at address ");
        }
        putn(p.get(PCB_A2));
    }
    putc('\n');
}

// Process `p` has ended, after every thread of it, and its pages are free
// (release). Servers, names and descriptors hear of it first
// (its devices did before its pages went). Then orphan its children, freeing
// those already ended, since nobody can wait for them now; hand how it ended to
// its parent if the parent waits for it, else stay as a zombie until the parent
// does. A process with no parent simply goes.
fn bury(p: Proc) {
    debug_assert(proc_held());
    let pid = p.pid();
    p.lock();
    // First: what reaches a live process tests the mark under this lock, so
    // nothing new arrives while the walks below run (design 5.6).
    p.set(PCB_GONE, 1);
    p.clear_alarm(); // nobody to ring for now
    // How it ended, as thread::end recorded it.
    p.set(PCB_A0, p.get(PCB_HOW));
    p.set(PCB_A1, p.get(PCB_CODE));
    p.unlock();
    ipc::ended(p);
    debug_assert(p.get(PCB_CALLERS) == 0); // each call to it has failed
    names::ended(pid);
    desc::ended(p);
    spawn::loader_ended(p);
    leave(p);
    let parent = p.get(PCB_PARENT);
    if parent < 0 {
        p.enter_alone(ST_EXITED); // nobody to tell
        return;
    }
    // waiter looks without the records' locks: the one it finds is tested again
    // with both, lowest first, and one that waits no longer sends it looking
    // for another.
    loop {
        match waiter(parent, pid) {
            Some(w) => {
                w.lock_with(p);
                if w.waits_in(ST_WAIT, parent, pid) {
                    hand_over(p, w);
                    w.ready(); // a hart waiting for work can run it
                    w.unlock_with(p);
                    break;
                }
                w.unlock_with(p);
            }
            None => {
                p.enter_alone(ST_ZOMBIE); // it waits for another, or none
                break;
            }
        }
    }
    signal::post_held(Proc::of(parent), SIGCHLD); // nothing, unless it catches it
}

// The children of `p`, which has ended, have no parent now, and its threads
// that nobody joined are free. Once init has died its children stay as they
// are: down.tst asks which were its own.
fn leave(p: Proc) {
    debug_assert(proc_held());
    let pid = p.pid();
    let keep = pid == 0 && kdata::down() != 0;
    let mut q = Proc::of(0);
    let end = Proc::end();
    while q.addr() < end {
        if q.get(PCB_PARENT) == pid {
            if !keep {
                q.set(PCB_PARENT, NO_PARENT);
                if !free_zombie(q) && !q.is_thread() {
                    jobs::orphaned(q);
                }
            }
        } else if q.state() == ST_ZOMBIE && q != p && q.get(PCB_SPACE) == pid {
            free_zombie(q);
        }
        q = q.next();
    }
}

// Free `q`'s slot if it is a zombie, under its lock: whether it was.
fn free_zombie(q: Proc) -> bool {
    debug_assert(proc_held());
    q.lock();
    let was = q.state() == ST_ZOMBIE;
    if was {
        q.enter(ST_EXITED);
    }
    q.unlock();
    was
}

// Whichever of the threads of process `parent` waits for `pid`: any may.
fn waiter(parent: Word, pid: Word) -> Option[Proc] {
    let mut q = Proc::of(0);
    let end = Proc::end();
    while q.addr() < end {
        if q.waits_in(ST_WAIT, parent, pid) {
            return Some(q);
        }
        q = q.next();
    }
    None
}
