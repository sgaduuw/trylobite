//! fill PATH: make PATH and write a page at a time until a write fails,
//! then say on standard output how many whole blocks went in, and on
//! standard error why it stopped (`fill: PATH: why`). Exit with 1: the
//! write that failed is the point of it, and a PATH that cannot be made
//! fails the same way, with no count.
#![no_std]

use trynum::Word;
use trystd::fs::OpenOptions;
use trystd::prelude::*;
use trystd::sys;

trystd::main!(run);

fn run() -> Word {
    let Some(path) = env::args().nth(1) else {
        Line::new().str("usage: fill PATH").eprint();
        return Word::ONE;
    };
    let mut f = match OpenOptions::new().write(true).create(true).mode_w(Word::new(0o644)).open(path) {
        Ok(f) => f,
        Err(e) => {
            Line::new().str("fill: ").str(path).str(": ").error(&e).eprint();
            return Word::ONE;
        }
    };
    // Static, not on the stack: a page of trytes is as much as a tool's
    // stack holds.
    static PAGE_OF_ZEROS: [u8; sys::index::PAGE] = [0; sys::index::PAGE];
    let mut written = Word::ZERO;
    let why = loop {
        match f.write(&PAGE_OF_ZEROS) {
            Ok(n) => written += Word::from_usize(n).unwrap_or(Word::ZERO),
            Err(e) => break e,
        }
    };
    Line::new().str("fill: ").str(path).str(": ").error(&why).eprint();
    let _ = Line::new().emit(written / sys::word::PAGE).print();
    Word::ONE
}
