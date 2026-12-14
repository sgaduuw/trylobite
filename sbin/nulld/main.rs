//! nulld: /dev/null (#297). What is written to it is taken whole and kept
//! nowhere; a read of it is at its end at once. init starts it from
//! /etc/init's `device null /sbin/nulld`, with the grant for the name.
#![no_std]

use trystd::device;
use trystd::io;
use trynum::Word;

trystd::main!(run);

fn run() -> io::Result<()> {
    device::serve(Word::new(0o666), |_| 0)
}
