//! modegrab PATH: as whoever runs it, wait for PATH and try to open it,
//! for writing and for reading. Once it holds a descriptor it says
//! `modegrab: held` and ends; when /done appears without that, `modegrab:
//! refused, least N`, N the least length it saw the file at (a file seen
//! only whole proves nothing about a window). How tests/test_permissions.py
//! checks that cp and tar make a private file private from the start, not
//! by a chmod after the data: the descriptor was checked once, at open, so
//! it outlives the chmod.
#![no_std]

use trynum::Word;
use trystd::fs::{self, File, OpenOptions};
use trystd::prelude::*;

trystd::main!(run);

fn run() -> Word {
    let Some(path) = env::args().nth(1) else {
        Line::new().str("usage: modegrab PATH").eprint();
        return Word::new(2);
    };
    let mut least = Word::MAX;
    loop {
        if let Ok(m) = fs::metadata(path) {
            least = least.min(m.len_w());
        }
        if OpenOptions::new().write(true).open(path).is_ok() || File::open(path).is_ok() {
            sayln!("modegrab: held");
            return Word::ZERO;
        }
        if fs::metadata("/done").is_ok() {
            sayln!("modegrab: refused, least ", least);
            return Word::ZERO;
        }
    }
}
