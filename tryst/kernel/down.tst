// Shutting down once init has died (docs/kernel.md, When init dies). Nobody
// starts init again, and nothing that ends is started again without it, so the
// kernel stops the machine in order, that what is held in memory reaches the
// disk: the programs are asked to end (SIGTERM), those left are ended, and the
// machine powers off once the servers have done what they were asked.
//
// A server is a process of the kernel's image, as only those drive devices;
// every other process runs a program file (PCB_FILE). Programs go in two rounds,
// those init started last, as init's own shutdown ends logd after what logs to
// it: svcd's services and the shell's jobs, then svcd, the shell and logd.

use console::puts;
use kdata;
use layout::HALT_INIT;
use layout::PCB_FILE;
use layout::PCB_PARENT;
use layout::SIGCONT;
use layout::SIGKILL;
use layout::SIGTERM;
use layout::ST_RECEIVE;
use proc::Proc;
use proc::lock_proc;
use proc::proc_held;
use proc::unlock_proc;
use sched;
use signal;

// What the machine is doing (`down`, kernel/data.s): 0 until init dies.
const OTHERS: Word = 1; // asking the programs init did not start to end,
const ALL: Word = 2; // ... every program,
const LAST: Word = 3; // ... or ending those left, and waiting for the servers

extern fn halt(code: Word);

// Init has died, by a fault, a panic among them (wait.tst, release).
pub fn begin() {
    puts("trylobite: init has died, shutting down\n");
    start(OTHERS);
}

// Whether `q` is a program that is left and `stage` is for. A process that
// ended stays a zombie for init, and a child of init's keeps it as its parent
// (wait.tst, leave).
fn concerns(stage: Word, q: Proc) -> bool {
    q.is_alive()
        && q.get(PCB_FILE) != 0 // a thread's is 0
        && (stage != OTHERS || q.get(PCB_PARENT) != 0)
}

// Go on to `stage`, which has DOWN_WAIT ticks: the clock then calls step.
fn start(stage: Word) {
    debug_assert(proc_held()); // down is PROC's, as the signals are
    kdata::set_down(stage);
    sched::down_waits();
    let mut q = Proc::of(0);
    let end = Proc::end();
    while q.addr() < end {
        if concerns(stage, q) {
            if stage == LAST {
                signal::post_held(q, SIGKILL);
            } else {
                signal::post_held(q, SIGTERM);
                signal::post_held(q, SIGCONT); // a stopped one could not act on it
            }
        }
        q = q.next();
    }
}

// A process has ended (wait.tst, release), or (`late`) a stage's time is up
// (sched.tst, wake_sleepers): go on once nobody is left that the stage waits for.
// The servers may still be busy after the last of the programs: idle powers off
// when they are not. Under PROC, as start posts signals; both callers hold nothing.
pub fn step(late: bool) {
    lock_proc();
    steps(late);
    unlock_proc();
}

fn steps(late: bool) {
    let mut late = late;
    while kdata::down() != 0 {
        let stage = kdata::down();
        if stage == LAST {
            if late {
                off("trylobite: a server is still busy, powering off\n");
            }
            return;
        }
        if !late && any_left(stage) {
            return;
        }
        late = false;
        start(stage + 1);
    }
}

fn any_left(stage: Word) -> bool {
    let mut q = Proc::of(0);
    let end = Proc::end();
    while q.addr() < end {
        if concerns(stage, q) {
            return true;
        }
        q = q.next();
    }
    false
}

// Nobody is ready (sched.tst, stuck, holding PROC and SCHED): power off if every
// process left is a server asleep in receive. One that waits for another's
// reply still has work.
pub fn idle() {
    debug_assert(proc_held());
    if kdata::down() != LAST {
        return;
    }
    let mut q = Proc::of(0);
    let end = Proc::end();
    while q.addr() < end {
        if q.is_alive() && q.state() != ST_RECEIVE {
            return;
        }
        q = q.next();
    }
    off("trylobite: every server is done, powering off\n");
}

fn off(why: [Tryte]) {
    puts(why);
    // SAFETY: kernel/sched.s's, under the kernel lock. It does not come back.
    unsafe { halt(HALT_INIT) }
}
