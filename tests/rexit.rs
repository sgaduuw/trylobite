//! rexit: what `main!` makes of `run`'s result (#223), chosen by the
//! first argument. `run` returns an `io::Result` of a `Result<Word,
//! Message>`, so one program takes each of the three reports: a word's
//! exit code, an `io::Error` and a `Message`. tests/test_exit.py holds
//! the exit code sh reports, and the line on standard error, to what
//! they should be.
#![no_std]

use trynum::Word;
use trystd::io::{Error, ErrorKind};
use trystd::prelude::*;
use trystd::process::Message;
use trystd::sys;

trystd::main!(run);

fn run() -> io::Result<Result<Word, Message>> {
    let code = match env::args().nth(1).unwrap_or("") {
        "zero" => Word::ZERO,
        "three" => Word::new(3),
        "top" => Word::new(2_147_483_647),
        "low" => Word::new(-2_147_483_648),
        // Past an i32: cut to one, 2^32 would be 0, success.
        "past" => Word::new(2_147_483_648),
        "big" => Word::new(4_294_967_296),
        "max" => Word::MAX,
        "noent" => return Err(Error::from_raw_w(sys::word::E_NOENT)),
        // The kernel's one code with no name (decision D, #223).
        "odd" => return Err(Error::from_raw_w(sys::word::E_AGAIN)),
        "custom" => return Err(Error::new(ErrorKind::Other, "custom why")),
        "message" => return Ok(Err(Message::new("only a message"))),
        // Longer than a Line holds, and said whole.
        "long" => return Ok(Err(Message::new("m".repeat(600)))),
        _ => Word::new(9),
    };
    Ok(Ok(code))
}
