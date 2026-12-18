//! rrandom: random bytes from the kernel's entropy pool, for
//! tests/test_random.py: a draw ("first"), then, after a line of input
//! and over a second (when the pool reseeds, taking up the interrupts
//! that line brought), another ("second"), and 1,024 bytes ("many") to
//! look at as a whole. Each is a name and the hex of its bytes.
#![no_std]

use trynum::Word;
use trystd::prelude::*;
use trystd::random;
use trystd::time::Duration;

trystd::main!(run);

fn hex(name: &str, bytes: &[u8]) {
    let mut out = io::stdout();
    let _ = out.write_all(name.as_bytes());
    let _ = out.write_all(b" ");
    for b in bytes {
        let d = b"0123456789abcdef";
        let _ = out.write_all(&[d[(b >> 4) as usize], d[(b & 15) as usize]]);
    }
    let _ = out.write_all(b"\n");
}

fn run() -> Word {
    hex("first", &random::array::<16>());
    let mut line = String::new();
    let _ = io::stdin().read_line(&mut line);
    thread::sleep(Duration::from_millis(Word::new(1100)));
    hex("second", &random::array::<16>());
    hex("many", &random::array::<1024>());
    Word::ZERO
}
