//! rpipe: process::pipe() with every descriptor in use fails with
//! E_MFILE and leaves the caller's descriptors as they were: standard
//! input among them, which trystd once closed on that answer. With two
//! closed, a pipe works.
#![no_std]

use trystd::fs::{close, dup2, is_open};
use trystd::prelude::*;
use trystd::{process, sys};

trystd::main!(run);

fn run() -> io::Result<()> {
    for fd in (sys::STDERR + 1)..sys::NDESC {
        dup2(sys::STDOUT, fd)?;
    }
    let full = match process::pipe() {
        Ok(_) => 0,
        Err(e) => e.raw_os_error().unwrap_or(0),
    };
    let stdin = is_open(sys::STDIN);
    close(sys::NDESC - 1);
    close(sys::NDESC - 2);
    let (r, w) = process::pipe()?;
    println!("full {} stdin {stdin} then {} {}", full == sys::E_MFILE, r.raw(), w.raw());
    Ok(())
}
