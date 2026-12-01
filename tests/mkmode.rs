//! mkmode [-d] OCTAL PATH: make a file, or with -d a directory, with
//! the mode OCTAL (less the umask), through OpenOptions::mode and
//! DirBuilder::mode: how the tests of the umask and of setgid make
//! something with a mode the shell's own tools never ask for.
#![no_std]

use trystd::fs::{DirBuilder, OpenOptions};
use trystd::prelude::*;

trystd::main!(run);

fn run() -> i32 {
    let mut args = env::args().skip(1).peekable();
    let dir = args.next_if(|a| *a == "-d").is_some();
    let (Some(mode), Some(path), None) = (args.next(), args.next(), args.next()) else {
        Line::new().str("usage: mkmode [-d] OCTAL PATH").eprint();
        return 2;
    };
    let Ok(mode) = u32::from_str_radix(mode, 8) else {
        Line::new().str("mkmode: ").str(mode).str(": not an octal number").eprint();
        return 2;
    };
    let made = if dir {
        DirBuilder::new().mode(mode).create(path)
    } else {
        OpenOptions::new().write(true).create_new(true).mode(mode).open(path).map(|_| ())
    };
    match made {
        Ok(()) => 0,
        Err(e) => {
            Line::new().str("mkmode: ").str(path).str(": ").error(&e).eprint();
            1
        }
    }
}
