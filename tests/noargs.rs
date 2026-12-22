//! noargs: run printenv with no arguments at all, not even its name, as
//! no shell does, for tests/test_tryst_programs.py. Exit as it does.
#![no_std]

use trynum::Word;
use trystd::prelude::*;
use trystd::process::spawn_file;

trystd::main!(run);

fn run() -> io::Result<Word> {
    let status = spawn_file(b"/bin/printenv", b"")?.wait()?;
    Ok(status.code().unwrap_or(Word::ONE))
}
