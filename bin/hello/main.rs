//! hello: say hello on standard output, and exit with 0; with nothing
//! there, exit with 1. The smallest program of bin/.
#![no_std]

use trynum::Word;
use trystd::prelude::*;

trystd::main!(run);

fn run() -> Word {
    let mut out = io::stdout();
    let said = out.write_all(b"hello from a balanced-ternary machine\n");
    Word::from(u8::from(said.and_then(|()| out.flush()).is_err()))
}
