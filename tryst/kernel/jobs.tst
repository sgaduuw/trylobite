// Job control (docs/kernel.md, Job control): process groups, signals to a
// whole group, and a parent hearing that a child stopped. Stopping and
// continuing themselves are signals' (signal.tst).
//
// A group is named by its leader's process number and lives in each member's
// record (PCB_PGRP). A new process joins the group its parent chose for its
// children (PCB_CPGRP): the parent's own, at first. The shell chooses a new
// group for a job's first program and that group for the rest before it
// starts them, so that no program of a job ever runs outside it: setpgrp on a
// child already running would leave a moment in which the console's foreground
// is not its group. A foreground job's programs also start held (PCB_CHELD,
// PCB_HELD), and the shell lets them go once their group has the console: else
// one could read the console before then, and be stopped for it (SIGTTIN).
// Held is not stopped: a Ctrl-Z typed before the release stops them for real,
// and the release leaves them stopped.

use cred;
use layout::E_INVAL;
use layout::E_NOCHILD;
use layout::E_NOPROC;
use layout::E_PERM;
use layout::FOR_SELF;
use layout::KILL_ANY;
use layout::KILL_CAUGHT;
use layout::KILL_STOPPED;
use layout::NPROC;
use layout::NSIG;
use layout::PCB_A0;
use layout::PCB_A1;
use layout::PCB_A2;
use layout::PCB_A3;
use layout::PCB_CHELD;
use layout::PCB_CPGRP;
use layout::PCB_HELD;
use layout::PCB_PARENT;
use layout::PCB_PGRP;
use layout::PCB_SIGNOTE;
use layout::PCB_STOP;
use layout::PCB_STOPWAIT;
use layout::PGRP_CHILDREN;
use layout::PGRP_NEW;
use layout::PGRP_RELEASE;
use layout::PGRP_SAME;
use layout::SIGCHLD;
use layout::SIGCONT;
use layout::SIGHUP;
use layout::ST_WAIT;
use layout::ST_ZOMBIE;
use layout::SYS_WAITPID;
use layout::WAIT_STOPPED;
use layout::WAIT_UNTRACED;
use proc::Proc;
use proc::is_pid;
use proc::lock_proc;
use proc::proc_held;
use proc::unlock_proc;
use signal;
use wait::child;
use wait::drives_any;

// A new process `c` of process `par` (spawn, under its PROC): the group par
// chose.
pub fn join(c: Proc, par: Proc) {
    debug_assert(proc_held()); // the groups are PROC's (design 3.3)
    let chose = par.get(PCB_CPGRP);
    c.set(PCB_PGRP, if chose == 0 {
        par.get(PCB_PGRP)
    } else if chose == 1 {
        c.pid()
    } else {
        chose - 2
    });
    if par.get(PCB_CHELD) != 0 {
        // Held before its first instruction: it parks on the way.
        c.set(PCB_HELD, 1);
        c.set(PCB_SIGNOTE, 1);
    }
}

// Whether process `q` descends from process `a` (a itself not).
fn descends(q: Proc, a: Word) -> bool {
    let mut x = q.get(PCB_PARENT);
    for _ in 0..NPROC {
        if !is_pid(x) {
            return false;
        }
        if x == a {
            return true;
        }
        x = Proc::of(x).get(PCB_PARENT);
    }
    false
}

// Whether `q` is a process (not a thread) that has not ended, in group `g`.
fn is_member(q: Proc, g: Word) -> bool {
    q.is_alive() && !q.is_thread() && q.get(PCB_PGRP) == g
}

// Whether process `me` may name group `g`: it is in it, or one of its
// descendants is.
fn may_join(me: Proc, g: Word) -> bool {
    if !is_pid(g) {
        return false;
    }
    let mut q = Proc::of(0);
    let end = Proc::end();
    while q.addr() < end {
        if is_member(q, g) && (q == me || descends(q, me.pid())) {
            return true;
        }
        q = q.next();
    }
    false
}

// Why a process may not name group `g`, which may_join refused.
fn refused(g: Word) -> Word {
    if is_pid(g) { E_PERM } else { E_INVAL }
}

// setpgrp(pid, pgrp, held). Under PROC, as are the other calls here: the
// groups, and the parents descends walks, are its.
pub fn setpgrp(p: Proc) -> Word {
    lock_proc();
    let r = sets(p);
    unlock_proc();
    r
}

fn sets(p: Proc) -> Word {
    debug_assert(proc_held());
    let me = p.space();
    let pid = p.get(PCB_A1);
    let g = p.get(PCB_A2);
    if pid == PGRP_RELEASE {
        return release(me, g);
    }
    if pid == PGRP_CHILDREN {
        return choose(me, g, p.get(PCB_A3));
    }
    let target = if pid == FOR_SELF || pid == me.pid() {
        me
    } else {
        match child(pid, me.pid()) {
            Some(c) => {
                if c.state() == ST_ZOMBIE {
                    return E_NOCHILD;
                }
                c
            }
            None => return E_NOCHILD,
        }
    };
    if g == PGRP_NEW || g == target.pid() {
        target.set(PCB_PGRP, target.pid());
    } else if may_join(me, g) {
        target.set(PCB_PGRP, g);
    } else {
        return refused(g);
    }
    0
}

// Let the descendants of `me` in group `g` go that started held.
fn release(me: Proc, g: Word) -> Word {
    if !is_pid(g) {
        return E_INVAL;
    }
    let mut q = Proc::of(0);
    let end = Proc::end();
    while q.addr() < end {
        if is_member(q, g) && descends(q, me.pid()) && q.get(PCB_HELD) != 0 {
            q.set(PCB_HELD, 0);
            signal::unpark(q);
        }
        q = q.next();
    }
    0
}

// The group the children of `me` start in from now on, and whether they start
// held.
fn choose(me: Proc, g: Word, held: Word) -> Word {
    if held != 0 && held != 1 {
        return E_INVAL;
    }
    let code = if g == PGRP_SAME {
        0
    } else if g == PGRP_NEW {
        1
    } else if may_join(me, g) {
        g + 2
    } else {
        return refused(g);
    };
    me.set(PCB_CPGRP, code);
    me.set(PCB_CHELD, held);
    0
}

// getpgrp(pid).
pub fn getpgrp(p: Proc) -> Word {
    lock_proc();
    let r = gets(p);
    unlock_proc();
    r
}

fn gets(p: Proc) -> Word {
    debug_assert(proc_held());
    let pid = p.get(PCB_A1);
    if pid == FOR_SELF {
        return p.space().get(PCB_PGRP);
    }
    match Proc::alive(pid) {
        Some(q) => q.space().get(PCB_PGRP),
        None => E_NOPROC,
    }
}

// killpg(pgrp, for, sig). PROC is held over the whole walk, so no member is
// buried, and its slot taken by another, between its test and its signal.
pub fn killpg(p: Proc) -> Word {
    lock_proc();
    let r = kills(p);
    unlock_proc();
    r
}

fn kills(p: Proc) -> Word {
    debug_assert(proc_held());
    let g = p.get(PCB_A1);
    let on_behalf = p.get(PCB_A2);
    let sig = p.get(PCB_A3);
    if sig < 0 || sig >= NSIG || !is_pid(g) {
        return E_INVAL;
    }
    // Whose descendants it reaches: None for any process but init.
    let root: Option[Word] = if on_behalf == KILL_ANY {
        None
    } else if on_behalf == FOR_SELF {
        Some(p.space().pid())
    } else if !drives_any(p) {
        return E_PERM;
    } else if is_pid(on_behalf) {
        Some(on_behalf)
    } else {
        return E_INVAL;
    };
    let mut found = false;
    let mut r = 0;
    let mut q = Proc::of(0);
    let end = Proc::end();
    while q.addr() < end {
        if is_member(q, g) && reaches(p, root, q) {
            found = true;
            if sig != 0 {
                let did = signal::post_held(q, sig);
                if did == KILL_STOPPED || did == KILL_CAUGHT && r == 0 {
                    r = did;
                }
            }
        }
        q = q.next();
    }
    if found { r } else { E_NOPROC }
}

// Whether killpg by `p` reaches `q`: a descendant of process `root`, or with
// None any process it may signal but init, which the rest needs.
fn reaches(p: Proc, root: Option[Word], q: Proc) -> bool {
    match root {
        Some(a) => descends(q, a),
        None => q != Proc::of(0) && cred::may_signal(p, q),
    }
}

// Process `c` has just stopped, by the signal in its PCB_STOP: a thread of its
// parent waiting for it with WAIT_UNTRACED hears so now, else a later waitpid
// will (PCB_STOPWAIT); the parent is sent SIGCHLD.
pub fn stopped(c: Proc) {
    debug_assert(proc_held()); // stop's
    let parent = c.get(PCB_PARENT);
    if !is_pid(parent) {
        return;
    }
    let mut q = Proc::of(0);
    let end = Proc::end();
    while q.addr() < end {
        // Without its lock first, as most records are not, then again with it.
        if waits_untraced(q, parent, c) {
            q.lock();
            if waits_untraced(q, parent, c) {
                q.set(PCB_A0, WAIT_STOPPED);
                q.set(PCB_A1, c.get(PCB_STOP));
                q.ready();
                c.set(PCB_STOPWAIT, 0);
                q.unlock();
                break;
            }
            q.unlock();
        }
        q = q.next();
    }
    signal::post_held(Proc::of(parent), SIGCHLD); // stop holds PROC
}

// Whether `q` is a thread of process number `parent` in waitpid for `c` with
// WAIT_UNTRACED.
fn waits_untraced(q: Proc, parent: Word, c: Proc) -> bool {
    q.waits_in(ST_WAIT, parent, c.pid())
        && q.get(PCB_A0) == SYS_WAITPID
        && q.get(PCB_A2) == WAIT_UNTRACED
}

// orphaned(pgrp): 1 if group a1 is orphaned, else 0; E_NOPROC for a group with
// nobody in it, E_INVAL for no group. Orphaned as POSIX has it: no process of
// it has a parent outside it that could set it going again. With no sessions
// here, any such parent counts; one that has ended counts for nothing, as bury
// leaves its children NO_PARENT. A stop sent to an orphaned group would last
// for ever, so consd answers its background read E_IO instead of sending
// SIGTTIN. A call of its own, not a word of proc's: it scans the process
// table, which proc, called for every process by ps and top, should not.
pub fn group_orphaned(p: Proc) -> Word {
    lock_proc();
    let r = orphans(p);
    unlock_proc();
    r
}

fn orphans(p: Proc) -> Word {
    debug_assert(proc_held());
    let g = p.get(PCB_A1);
    if !is_pid(g) {
        return E_INVAL;
    }
    let mut r = E_NOPROC;
    let mut q = Proc::of(0);
    let end = Proc::end();
    while q.addr() < end {
        if is_member(q, g) {
            r = 1;
            if let Some(par) = Proc::alive(q.get(PCB_PARENT)) {
                if par.get(PCB_PGRP) != g {
                    return 0;
                }
            }
        }
        q = q.next();
    }
    r
}

// Process `q` has lost its parent (wait.tst, bury): if it is stopped, nobody
// is left to set it going, so it is sent SIGHUP, which ends it unless it
// catches or ignores it, and SIGCONT, as Unix does to a stopped group its
// session leaves.
pub fn orphaned(q: Proc) {
    debug_assert(proc_held()); // bury's
    if q.get(PCB_STOP) != 0 {
        signal::post_held(q, SIGHUP); // bury holds PROC
        signal::post_held(q, SIGCONT);
    }
}
