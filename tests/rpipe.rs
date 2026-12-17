//! rpipe: process::pipe() with every descriptor in use fails with
//! E_MFILE and leaves the caller's descriptors as they were: standard
//! input among them, which trystd once closed on that answer. With two
//! closed, a pipe works.
#![no_std]

use trynum::Word;
use trystd::fs::{close_w, dup2_w, is_open_w};
use trystd::prelude::*;
use trystd::process;
use trystd::sys::word;

trystd::main!(run);

fn run() -> io::Result<()> {
    let mut fd = word::STDERR + Word::ONE;
    while fd < word::NDESC {
        dup2_w(word::STDOUT, fd)?;
        fd += Word::ONE;
    }
    let full = match process::pipe() {
        Ok(_) => Word::ZERO,
        Err(e) => Word::new(e.raw_os_error().unwrap_or(0).into()),
    };
    let stdin = if is_open_w(word::STDIN) { "true" } else { "false" };
    close_w(word::NDESC - Word::ONE);
    close_w(word::NDESC - Word::new(2));
    let (r, w) = process::pipe()?;
    let full = if full == word::E_MFILE { "true" } else { "false" };
    sayln!("full ", full, " stdin ", stdin, " then ", r.raw_w(), " ", w.raw_w());
    Ok(())
}
