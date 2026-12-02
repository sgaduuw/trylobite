//! svcparent: a service that waits a while, then says its parent's (svcd's)
//! real user id, group ids and supplementary groups, for
//! tests/test_svcd_review.py: svcd must have put its own back after
//! starting each service.
#![no_std]

use trystd::prelude::*;
use trystd::{os, process, thread, users};

trystd::main!(run);

fn run() -> i32 {
    let Some(parent) = os::process(process::id()).and_then(|p| p.parent) else {
        return 1;
    };
    thread::sleep_ticks(2_000_000);
    let Ok(c) = users::cred(Some(parent)) else { return 1 };
    let mut line = Line::new();
    line.str("svcparent uid=").num(c.ruid as i64).byte(b',').num(c.euid as i64).byte(b',').num(c.suid as i64);
    line.str(" gid=").num(c.rgid as i64).byte(b',').num(c.egid as i64).byte(b',').num(c.sgid as i64);
    line.str(" groups=").num(c.groups().len() as i64);
    line.print().is_err() as i32
}
