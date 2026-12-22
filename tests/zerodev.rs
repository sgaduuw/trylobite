//! zerodev: a null device whose writes take nothing, answering 0 to each
//! (tests/test_tryst_programs.py).
#![no_std]

use trynum::Word;
use trystd::prelude::*;
use trystd::sys::{self, Received, word};

trystd::main!(run);

fn run() -> io::Result<()> {
    sys::check(sys::call(word::SYS_IOCALL, &[word::DEV_FD, word::IO_MKDEV, Word::new(0o666)]))?;
    loop {
        let Received::Call { from, words: [op, ..] } = sys::receive() else { continue };
        let answer = if op == word::PASSED {
            sys::call(word::SYS_GIVE, &[from, Word::ZERO])
        } else {
            Word::ZERO
        };
        let _ = sys::reply(from, answer);
    }
}
