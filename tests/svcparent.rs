//! svcparent: a service that waits a while, then says its parent's (svcd's)
//! real user id, group ids and supplementary groups, for
//! tests/test_svcd_review.py: svcd must have put its own back after
//! starting each service.
#![no_std]

use trynum::Word;
use trystd::prelude::*;
use trystd::{os, process, thread, users};

trystd::main!(run);

fn run() -> Word {
    let Some(parent) = os::process_w(process::id_w()).and_then(|p| p.parent_w()) else {
        return Word::ONE;
    };
    thread::sleep_ticks_w(Word::new(2_000_000));
    let Ok(c) = users::cred_w(Some(parent)) else { return Word::ONE };
    let mut line = Line::new();
    line.str("svcparent uid=").emit(c.ruid).byte(b',').emit(c.euid).byte(b',').emit(c.suid);
    line.str(" gid=").emit(c.rgid).byte(b',').emit(c.egid).byte(b',').emit(c.sgid);
    line.str(" groups=").emit(c.groups().len());
    Word::from(u8::from(line.print().is_err()))
}
