//! mkmode [-d] OCTAL PATH: make a file, or with -d a directory, with
//! the mode OCTAL (less the umask), through OpenOptions::mode and
//! DirBuilder::mode: how the tests of the umask and of setgid make
//! something with a mode the shell's own tools never ask for.
#![no_std]

use trynum::Word;
use trystd::fs::{DirBuilder, OpenOptions};
use trystd::prelude::*;

trystd::main!(run);

fn run() -> Word {
    let mut args = env::args().skip(1).peekable();
    let dir = args.next_if(|a| *a == "-d").is_some();
    let (Some(mode), Some(path), None) = (args.next(), args.next(), args.next()) else {
        Line::new().str("usage: mkmode [-d] OCTAL PATH").eprint();
        return Word::new(2);
    };
    let Some(mode) = octal(mode) else {
        Line::new().str("mkmode: ").str(mode).str(": not an octal number").eprint();
        return Word::new(2);
    };
    let made = if dir {
        DirBuilder::new().mode_w(mode).create(path)
    } else {
        OpenOptions::new().write(true).create_new(true).mode_w(mode).open(path).map(|_| ())
    };
    match made {
        Ok(()) => Word::ZERO,
        Err(e) => {
            Line::new().str("mkmode: ").str(path).str(": ").error(&e).eprint();
            Word::ONE
        }
    }
}

/// OCTAL's value: its digits, 0 to 7, as many as a word holds.
fn octal(s: &str) -> Option<Word> {
    if s.is_empty() {
        return None;
    }
    s.bytes().try_fold(Word::ZERO, |n, b| {
        let d = b.checked_sub(b'0').filter(|d| *d < 8)?;
        n.checked_mul(Word::new(8))?.checked_add(Word::from(d))
    })
}
