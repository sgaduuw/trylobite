//! regain: whether an id of root's this process still has lets it be root
//! again, as a saved one would.
#![no_std]

use trynum::Word;
use trystd::prelude::*;
use trystd::users;

trystd::main!(run);

fn run() -> Word {
    let gid = users::setresgid(None, Some(Word::ZERO), None).is_ok();
    let uid = users::setresuid(None, Some(users::ROOT), None).is_ok();
    let _ = Line::new()
        .str(if gid { "gid kept" } else { "gid gone" })
        .str(if uid { ", uid kept" } else { ", uid gone" })
        .print();
    Word::ZERO
}
