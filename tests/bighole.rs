//! bighole FILE: make FILE 123,456,789 trytes, all but the last a hole,
//! for tests/test_ls.py.
#![no_std]

use trynum::Word;
use trystd::fs::File;
use trystd::io::{Seek, SeekFrom, Write};
use trystd::prelude::*;

trystd::main!(run);

fn run() -> Word {
    let Some(path) = env::args().nth(1) else { return Word::new(2) };
    if make(path).is_err() { Word::ONE } else { Word::ZERO }
}

fn make(path: &str) -> io::Result<()> {
    let mut file = File::create(path)?;
    file.seek(SeekFrom::Start(123_456_788))?;
    file.write_all(b"x")
}
