//! svcset: a service that sets the rules of its own log (IO_LOGSET on
//! standard error) to 65,536 KiB, 243 files and the console, says what
//! that gave, then 100 lines; for tests/test_svcd_log.py.
#![no_std]

use trynum::Word;
use trystd::prelude::*;
use trystd::sys::{self, Words, index, word};

trystd::main!(run);

fn run() -> Word {
    let mut rules: Words<{ index::LOG_RULES + 4 }> = Words::new();
    let to = [(index::LR_SIZE, 65_536), (index::LR_KEEP, 243), (index::LR_AGE, 0), (index::LR_CONSOLE, 1)];
    for (at, n) in to {
        rules.set_word(at, Word::new(n));
    }
    let gave = sys::call(word::SYS_IOCALL, &[word::STDERR, word::IO_LOGSET, rules.ptr(), Word::ZERO]);
    esayln!("set ", gave);
    for n in 1..=100usize {
        esayln!("a line of the service's, ", n);
    }
    Word::ZERO
}
