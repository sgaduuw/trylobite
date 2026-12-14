//! spin: loop forever without a system call, a runaway to try Ctrl-C
//! on. Only the timer takes the hart away from it.
#![no_std]

use trynum::Word;

trystd::main!(run);

fn run() -> Word {
    #[allow(clippy::empty_loop)]
    loop {}
}
