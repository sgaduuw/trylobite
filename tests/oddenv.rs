//! oddenv [NAME]...: run printenv with these arguments in an environment
//! no shell makes, for tests/test_tryst_programs.py: a name with no =, an
//! empty name, and a name twice. Exit as printenv does.
#![no_std]

use trynum::Word;
use trystd::prelude::*;
use trystd::process::Command;
use trystd::sys;

trystd::main!(run);

static BLOCK: &[u8] = b"A\0=x\0B=1\0B=2\0\0";

fn run() -> io::Result<Word> {
    sys::check(sys::call(sys::word::SYS_ENVIRON, &[sys::len(BLOCK.as_ptr() as usize)]))?;
    let status = Command::new("/bin/printenv").args(env::args().skip(1)).status()?;
    Ok(status.code().unwrap_or(Word::ONE))
}
