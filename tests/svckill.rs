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

use trynum::Word;
use trystd::prelude::*;
use trystd::sys::word;
use trystd::{os, process, signal, thread, users};

trystd::main!(run);

/// Tries between looks at the process table, which costs a call a slot.
const TRIES: usize = 64;

fn run() -> Word {
    let me = process::id_w();
    let Some(parent) = os::process_w(me).and_then(|p| p.parent_w()) else {
        return Word::ONE;
    };
    let Ok(mine) = users::cred_w(None) else { return Word::ONE };
    let _ = Line::new().str("svckill running").print();
    let mut tries = 0usize;
    loop {
        if signal::kill_w(parent, word::SIGKILL).is_ok() {
            sayln!("svckill killed ", parent);
            return Word::ZERO;
        }
        tries += 1;
        if tries % TRIES == 0 && past(me, parent, mine.ruid) {
            let _ = Line::new().str("svckill refused").print();
            return Word::ZERO;
        }
        thread::yield_now();
    }
}

/// Whether svcd (`parent`) has started another service and has a real
/// user id other than `ruid`: the moment has passed.
fn past(me: Word, parent: Word, ruid: Word) -> bool {
    let sibling = os::processes_w().any(|(pid, p)| pid != me && p.parent_w() == Some(parent));
    sibling && users::cred_w(Some(parent)).is_ok_and(|c| c.ruid != ruid)
}
