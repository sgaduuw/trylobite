//! rclock: the time of day on a thread of its own (tests/test_clock.py).
//! `SystemTime::now()` hands its microseconds back in the calling
//! thread's own words, as every system call does, so a thread other
//! than the first must read the same time as the first, and must not
//! disturb what the first thread's last call left.
#![no_std]

use core::sync::atomic::{AtomicBool, Ordering};
use trynum::Word;
use trystd::prelude::*;
use trystd::sys;
use trystd::time::SystemTime;

trystd::main!(run);

static GO: AtomicBool = AtomicBool::new(false);
static DONE: AtomicBool = AtomicBool::new(false);

fn run() -> Word {
    let first = SystemTime::now().unix_seconds_w();
    // A thread's words start empty. SYS_MONOTONIC leaves its nanoseconds
    // in a thread's own word 0, so the clock has junk to get right.
    let other = thread::spawn(|| {
        let _ = sys::call_w(sys::word::SYS_MONOTONIC, &[]);
        SystemTime::now().unix_seconds_w()
    })
    .join();
    let other = match other {
        Ok(other) => other,
        Err(e) => {
            Line::new().str("rclock: ").error(&e).eprint();
            return Word::ONE;
        }
    };
    let agree = if (other - first).abs() <= Word::ONE { "true" } else { "false" };
    sayln!("agree ", agree, " ", first, " ", other);

    // The first thread's last call leaves a value in its word 0; the
    // other thread asks the time over and over once told to, while this
    // one spins with no call of its own to overwrite that word (spawn
    // is a call too, so the thread is made first).
    let h = thread::spawn(|| {
        while !GO.load(Ordering::SeqCst) {}
        for _ in 0..50 {
            let _ = SystemTime::now();
        }
        DONE.store(true, Ordering::SeqCst);
    });
    // SYS_MONOTONIC leaves its nanoseconds in a1, word 0: some value
    // other than 0, which the seconds since the start are not, yet.
    let _ = sys::call_w(sys::word::SYS_MONOTONIC, &[]);
    let kept = sys::more_w(0);
    GO.store(true, Ordering::SeqCst);
    let mut kept_through = true;
    while !DONE.load(Ordering::SeqCst) {
        kept_through &= sys::more_w(0) == kept;
    }
    if let Err(e) = h.join() {
        Line::new().str("rclock: ").error(&e).eprint();
        return Word::ONE;
    }
    sayln!("precondition ", if kept != Word::ZERO { "true" } else { "false" });
    sayln!("kept ", if kept_through { "true" } else { "false" });
    Word::ZERO
}
