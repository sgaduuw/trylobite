//! rsqrt [N]: the square roots of 1 to N (10 if not given, at most 99),
//! found by Newton's method in trynum's Float, the machine's ternary
//! floats, and printed as Rust's `{}` prints a float: the shortest
//! decimal that reads back as the same float.
#![no_std]

use trynum::{Float, Word};
use trystd::prelude::*;

trystd::main!(run);

/// The number from 1 to 99 in `arg`, if it is one.
fn number(arg: &[u8]) -> Option<Word> {
    let mut n = Word::ZERO;
    for &c in arg {
        if !c.is_ascii_digit() {
            return None;
        }
        n = n * Word::new(10) + Word::from(c - b'0');
        if n > Word::new(99) {
            return None;
        }
    }
    if n >= Word::ONE { Some(n) } else { None }
}

/// The square root of `x`, at least 1, by Newton's method: from x, each
/// step averages the guess with x over it, until a step no longer
/// brings it down.
fn sqrt(x: Float) -> Float {
    let two = Float::from_word(Word::new(2));
    let mut r = x;
    loop {
        let next = (r + x / r) / two;
        if next >= r {
            return r;
        }
        r = next;
    }
}

fn run() -> Word {
    let n = match env::args().nth(1) {
        None => Word::new(10),
        Some(a) => match number(a.as_bytes()) {
            Some(n) => n,
            None => {
                esayln!("usage: rsqrt [N], N from 1 to 99");
                return Word::ONE;
            }
        },
    };
    let mut k = Word::ONE;
    while k <= n {
        sayln!("sqrt(", k, ") = ", sqrt(Float::from_word(k)));
        k += Word::ONE;
    }
    Word::ZERO
}
