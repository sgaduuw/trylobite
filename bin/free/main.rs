//! free: say how much memory there is, how much is in use and how much
//! is free, in pages and in trytes, on standard output, as Unix's free
//! does. In use is everything not free: the kernel, the program images,
//! the kernel's log and every process's pages. Exit with 0, or with 1 if
//! output fails.
#![no_std]

use trynum::Word;
use trystd::io::form::Right;
use trystd::prelude::*;
use trystd::{os, sys};

trystd::main!(run);

fn run() -> Word {
    Word::from(u8::from(say().is_err()))
}

fn say() -> io::Result<()> {
    let info = os::info();
    let (total, free) = (info.pages_w(), info.free_pages_w());
    let mut line = Line::new();
    line.str("               total        used        free").print()?;
    for (unit, label) in [(Word::ONE, "pages:  "), (sys::word::PAGE, "trytes: ")] {
        line.str(label).emit(Right(total * unit, 12));
        line.emit(Right((total - free) * unit, 12)).emit(Right(free * unit, 12)).print()?;
    }
    Ok(())
}
