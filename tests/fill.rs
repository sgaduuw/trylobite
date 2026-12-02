//! fill PATH: make PATH and write a page at a time until a write fails,
//! then say on standard output how many whole blocks went in, and on
//! standard error why it stopped (`fill: PATH: why`). Exit with 1: the
//! write that failed is the point of it, and a PATH that cannot be made
//! fails the same way, with no count.
#![no_std]

use trystd::fs::OpenOptions;
use trystd::prelude::*;
use trystd::sys;

trystd::main!(run);

fn run() -> i32 {
    let Some(path) = env::args().nth(1) else {
        Line::new().str("usage: fill PATH").eprint();
        return 1;
    };
    let mut f = match OpenOptions::new().write(true).create(true).mode(0o644).open(path) {
        Ok(f) => f,
        Err(e) => {
            Line::new().str("fill: ").str(path).str(": ").error(&e).eprint();
            return 1;
        }
    };
    // Static, not on the stack: a page of trytes is as much as a tool's
    // stack holds.
    static PAGE_OF_ZEROS: [u8; sys::PAGE as usize] = [0; sys::PAGE as usize];
    let mut written: u64 = 0;
    let why = loop {
        match f.write(&PAGE_OF_ZEROS) {
            Ok(n) => written += n as u64,
            Err(e) => break e,
        }
    };
    Line::new().str("fill: ").str(path).str(": ").error(&why).eprint();
    let mut line = Line::new();
    line.num((written / sys::PAGE as u64) as i64);
    if line.print().is_err() {
        return 1;
    }
    1
}
