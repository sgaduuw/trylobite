//! zerodev: a null device whose first write takes nothing, answered 0, and
//! whose later ones take all they are given (tests/test_tryst_programs.py).
#![no_std]

use trynum::Word;
use trystd::prelude::*;
use trystd::sys::{self, Received, word};

trystd::main!(run);

fn run() -> io::Result<()> {
    sys::check(sys::call(word::SYS_IOCALL, &[word::DEV_FD, word::IO_MKDEV, Word::new(0o666)]))?;
    let mut first = true;
    loop {
        let Received::Call { from, words: [op, _, _, n], .. } = sys::receive() else { continue };
        let answer = if op == word::PASSED {
            sys::call(word::SYS_GIVE, &[from, Word::ZERO])
        } else if op == word::IO_WRITE && !first {
            n
        } else {
            first &= op != word::IO_WRITE;
            Word::ZERO
        };
        let _ = sys::reply(from, answer);
    }
}
