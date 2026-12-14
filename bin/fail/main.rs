//! fail: exit with code 3 at once, so the shell has something to report.
#![no_std]

use trynum::Word;

trystd::main!(run);

fn run() -> Word {
    Word::new(3)
}
