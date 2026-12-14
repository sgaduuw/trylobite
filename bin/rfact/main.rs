//! rfact [N]: the factorials from 1! to N! (20 if not given, and at
//! most 25, the last that fits a double word), in a table. Ternary
//! integers past 64 bits, through trynum's DWord.
#![no_std]

use trynum::{DWord, Word};
use trystd::io::form::Right;
use trystd::prelude::*;

trystd::main!(run);

/// The number from 1 to 25 in `arg`, if it is one.
fn number(arg: &[u8]) -> Option<Word> {
    let mut n = Word::ZERO;
    for &c in arg {
        if !c.is_ascii_digit() {
            return None;
        }
        n = n * Word::new(10) + Word::from(c - b'0');
        if n > Word::new(25) {
            return None;
        }
    }
    if n >= Word::ONE { Some(n) } else { None }
}

fn run() -> Word {
    let n = match env::args().nth(1) {
        None => Word::new(20),
        Some(a) => match number(a.as_bytes()) {
            Some(n) => n,
            None => {
                esayln!("usage: rfact [N], N from 1 to 25");
                return Word::ONE;
            }
        },
    };
    let mut f = DWord::ONE;
    let mut k = Word::ONE;
    while k <= n {
        f = f * DWord::from(k);
        sayln!(Right(k, 2), "! = ", Right(f, 39));
        k += Word::ONE;
    }
    Word::ZERO
}
