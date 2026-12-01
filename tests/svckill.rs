//! svckill: a service that tries, over and over, to send SIGKILL to its
//! parent, svcd, for tests/test_svcd_review.py. A service user must not
//! be able to signal svcd (docs/kernel.md, Users); it says `svckill killed N` if it ever could.
#![no_std]

use trystd::prelude::*;
use trystd::{os, process, signal};

trystd::main!(run);

fn run() -> i32 {
    let Some(parent) = os::process(process::id()).and_then(|p| p.parent) else {
        return 1;
    };
    let _ = Line::new().str("svckill running").print();
    loop {
        if signal::kill(parent as i32, signal::SIGKILL).is_ok() {
            let _ = Line::new().str("svckill killed ").num(parent as i64).print();
            return 0;
        }
    }
}
