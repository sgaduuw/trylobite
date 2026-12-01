//! modegrab PATH: as whoever runs it, wait for PATH and try to open it,
//! for writing and for reading. Once it holds a descriptor it says
//! `modegrab: held` and ends; when /done appears without that, `modegrab:
//! refused, least N`, N the least length it saw the file at (a file seen
//! only whole proves nothing about a window). How tests/test_permissions.py
//! checks that cp and tar make a private file private from the start, not
//! by a chmod after the data: the descriptor was checked once, at open, so
//! it outlives the chmod.
#![no_std]

use trystd::fs::{self, File, OpenOptions};
use trystd::prelude::*;

trystd::main!(run);

fn run() -> i32 {
    let Some(path) = env::args().nth(1) else {
        Line::new().str("usage: modegrab PATH").eprint();
        return 2;
    };
    let mut least = u64::MAX;
    loop {
        if let Ok(m) = fs::metadata(path) {
            least = least.min(m.len());
        }
        if OpenOptions::new().write(true).open(path).is_ok() || File::open(path).is_ok() {
            let _ = Line::new().str("modegrab: held").print();
            return 0;
        }
        if fs::metadata("/done").is_ok() {
            let _ = Line::new().str("modegrab: refused, least ").num(least as i64).print();
            return 0;
        }
    }
}
