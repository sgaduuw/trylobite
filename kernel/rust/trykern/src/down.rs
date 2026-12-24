//! Shutting down once init has died (docs/kernel.md, When init dies).
//! Nobody starts init again, and nothing that ends is started again
//! without it, so the kernel stops the machine in order, that what is
//! held in memory reaches the disk: the programs are asked to end
//! (SIGTERM), those left are ended, and the machine powers off once the
//! servers have done what they were asked.
//!
//! A server is a process of the kernel's image, as only those drive
//! devices; every other process runs a program file (PCB_FILE). Programs
//! go in two rounds, those init started last, as init's own shutdown
//! ends logd after what logs to it: svcd's services and the shell's
//! jobs, then svcd, the shell and logd.

use crate::kdata::{read, write};
use crate::layout::*;
use crate::proc::Proc;
use crate::word::{Time, Word};
use crate::{console::puts, sched, signal};

/// What the machine is doing (`down`, kernel/data.s): 0 until init dies.
/// Asking the programs init did not start to end,
const OTHERS: Word = 1;
/// ... every program,
const ALL: Word = 2;
/// ... or ending those left, and waiting for the servers.
const LAST: Word = 3;

unsafe extern "C" {
    static msg_down: u8;
    static msg_off: u8;
    static msg_busy: u8;
    /// kernel/sched.s: power off with code a0.
    fn halt(code: Word) -> !;
}

/// Whether init has died: no program is started any more.
pub fn going() -> bool {
    read::down() != 0
}

/// Init has died, by a fault, a panic among them: start.
pub fn begin() {
    // SAFETY: only its address is taken (kernel/data.s).
    puts(unsafe { &raw const msg_down });
    start(OTHERS);
}

/// The programs left. A process that ended stays a zombie for init.
fn programs() -> impl Iterator<Item = Proc> {
    Proc::table().filter(|&q| {
        !q.is(ST_EXITED) && !q.is(ST_ZOMBIE) && !q.is_thread() && q.get(PCB_FILE) != 0
    })
}

/// Whether init started `q`: a child of its keeps it as its parent
/// (wait::bury).
fn inits(q: Proc) -> bool {
    q.get(PCB_PARENT) == 0
}

/// Go on to `stage`, which has DOWN_WAIT ticks.
fn start(stage: Word) {
    write::down(stage);
    let end = Time::now().plus(DOWN_WAIT);
    write::down_at(end.low);
    write::down_ath(end.high);
    sched::wake_at(end);
    for q in programs() {
        if stage == LAST {
            signal::post(q, SIGKILL);
        } else if stage == ALL || !inits(q) {
            signal::post(q, SIGTERM);
            signal::post(q, SIGCONT); // a stopped one could not act on it
        }
    }
}

/// A process has ended, or (`late`) a stage's time is up: go on once
/// nobody is left that the stage waits for. The servers may still be busy
/// after the last of the programs: `idle` powers off when they are not.
pub fn step(mut late: bool) {
    while going() {
        let stage = read::down();
        if stage == LAST {
            if late {
                // SAFETY: only its address is taken (kernel/data.s).
                off(unsafe { &raw const msg_busy });
            }
            return;
        }
        if !late && programs().any(|q| stage == ALL || !inits(q)) {
            return;
        }
        late = false;
        start(stage + 1);
    }
}

/// The clock has woken the sleepers (sched.rs): see to the stage's time.
pub fn tick(now: Time) {
    if !going() {
        return;
    }
    let end = Time { high: read::down_ath(), low: read::down_at() };
    if end <= now {
        step(true);
    } else {
        sched::wake_at(end);
    }
}

/// Nobody is ready: power off if every process left is a server asleep in
/// receive. One that waits for another's reply still has work.
pub fn idle() {
    if read::down() == LAST
        && Proc::table().all(|q| q.is(ST_EXITED) || q.is(ST_ZOMBIE) || q.is(ST_RECEIVE))
    {
        // SAFETY: only its address is taken (kernel/data.s).
        off(unsafe { &raw const msg_off });
    }
}

fn off(why: *const u8) -> ! {
    puts(why);
    // SAFETY: the kernel lock is held, and nothing runs after it.
    unsafe { halt(HALT_INIT) }
}
