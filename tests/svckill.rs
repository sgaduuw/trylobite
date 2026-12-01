//! svckill: a service that tries, over and over, to send SIGKILL to its
//! parent, svcd, for tests/test_svcd_review.py. A service user must not
//! be able to signal svcd (docs/kernel.md, Users); it says `svckill killed
//! N` if it ever could. It tries once a turn while svcd starts the next
//! services as the same user, the moments that once let the signal
//! through (svcd's real id was theirs for the whole of a start, many
//! turns), and stops, saying `svckill refused`, once another service is
//! there and svcd's real user id is not this one's. Spinning without a
//! yield, or on after that, only kept a one-hart machine from finishing.
#![no_std]

use trystd::prelude::*;
use trystd::{os, process, signal, thread, users};

trystd::main!(run);

/// Tries between looks at the process table, which costs a call a slot.
const TRIES: u32 = 64;

fn run() -> i32 {
    let me = process::id();
    let Some(parent) = os::process(me).and_then(|p| p.parent) else {
        return 1;
    };
    let Ok(mine) = users::cred(None) else { return 1 };
    let _ = Line::new().str("svckill running").print();
    let mut tries = 0u32;
    loop {
        if signal::kill(parent as i32, signal::SIGKILL).is_ok() {
            let _ = Line::new().str("svckill killed ").num(parent as i64).print();
            return 0;
        }
        tries += 1;
        if tries % TRIES == 0 && past(me, parent, mine.ruid) {
            let _ = Line::new().str("svckill refused").print();
            return 0;
        }
        thread::yield_now();
    }
}

/// Whether svcd (`parent`) has started another service and has a real
/// user id other than `ruid`: the moment has passed.
fn past(me: u32, parent: u32, ruid: u32) -> bool {
    let sibling = os::processes().any(|(pid, p)| pid != me && p.parent == Some(parent));
    sibling && users::cred(Some(parent)).is_ok_and(|c| c.ruid != ruid)
}
