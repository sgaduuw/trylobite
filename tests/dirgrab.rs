//! dirgrab PREFIX COUNT NAME: as whoever runs it, try to make each of
//! PREFIX0/NAME to PREFIX<COUNT-1>/NAME (a file in a directory that may
//! not be there yet, or may be private) with read and
//! write, one directory after another as tar makes them, hammering each
//! until its directory exists, and counting the refusals that came while
//! it did. Many paths, many directories to be caught in the
//! one instant between a mkdir and its chmod. Once it holds one it
//! waits for /done, reads what is in it through the descriptor and says
//! `dirgrab: read N`; when /done appears first it says `dirgrab: refused,
//! tries N`. How tests/test_permissions.py checks that tar x makes a
//! private directory private as it makes it: a file planted in it then
//! is the one tar writes a private member into.
#![no_std]

use trynum::Word;
use trystd::fs::{self, OpenOptions};
use trystd::io::Read;
use trystd::prelude::*;

trystd::main!(run);

fn run() -> Word {
    let mut args = env::args().skip(1);
    let (Some(prefix), Some(count), Some(name)) = (args.next(), args.next(), args.next()) else {
        Line::new().str("usage: dirgrab PREFIX COUNT NAME").eprint();
        return Word::new(2);
    };
    let count = count.bytes().fold(Word::ZERO, |a, c| a.wrapping_mul(Word::new(10)).wrapping_add(Word::from(c) - Word::new(48)));
    let mut tries = Word::ZERO;
    // Follow the extraction: hammer the open for one directory's file until
    // the directory is there (made, or refused to us), then the next, so
    // that the attempt is always already waiting when tar makes it.
    let mut n = Word::ZERO;
    while n < count {
        let mut dir = Line::new();
        dir.str(prefix).emit(n);
        let mut path = Line::new();
        path.str(prefix).emit(n).str("/").str(name);
        loop {
            match OpenOptions::new().read(true).write(true).create(true).open(path.as_bytes()) {
                Ok(mut f) => {
                    while fs::metadata("/done").is_err() {}
                    let mut n = 0;
                    let mut buf = [0u8; 512];
                    while let Ok(got) = f.read(&mut buf) {
                        if got == 0 {
                            break;
                        }
                        n += got;
                    }
                    sayln!("dirgrab: read ", n);
                    return Word::ZERO;
                }
                Err(_) if fs::metadata(dir.as_bytes()).is_ok() => {
                    tries += Word::ONE;
                    break;
                }
                Err(_) => {}
            }
        }
        n += Word::ONE;
    }
    while fs::metadata("/done").is_err() {}
    sayln!("dirgrab: refused, tries ", tries);
    Word::ZERO
}
