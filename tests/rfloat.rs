//! rfloat: trynum's Float on detrytus. Each line of standard input is an
//! operation and its operands, words in decimal, as in
//! crates/trynum/tests/floats.txt without the answer; rfloat writes the
//! answer of each, a word a line, or for `show` the float in decimal
//! (`Float::write_decimal`). tests/test_float.py holds them to that
//! file, which trynum's host tests are held to too, so the machine's
//! instructions and the host's model agree wherever the file looks.
#![no_std]

use core::cmp::Ordering;
use core::num::FpCategory;

use trynum::{Float, Word};
use trystd::prelude::*;

trystd::main!(run);

/// A word in decimal, a `-` first if negative.
fn word(text: &[u8]) -> Option<Word> {
    let (negative, digits) = match text.split_first() {
        Some((b'-', rest)) => (true, rest),
        _ => (false, text),
    };
    let mut v = Word::ZERO;
    for &c in digits {
        let d = Word::from(c.wrapping_sub(b'0'));
        if d > Word::new(9) {
            return None;
        }
        v = v.checked_mul(Word::new(10))?.checked_add(d)?;
    }
    Some(if negative { -v } else { v })
}

fn trit(b: bool) -> Word {
    if b { Word::ONE } else { -Word::ONE }
}

/// A predicate as `feq`, `flt` and `fle` answer it: 0 for a NaN.
fn kleene(a: Float, b: Float, holds: bool) -> Word {
    if a.is_nan() || b.is_nan() { Word::ZERO } else { trit(holds) }
}

fn answer(op: &[u8], w: &[Word]) -> Option<Word> {
    let f = |i: usize| w.get(i).map(|&x| Float::from_trits(x));
    let bits = |x: Float| Some(x.to_trits());
    let (a, b) = (f(0)?, f(1).unwrap_or(Float::ZERO));
    match op {
        b"sqrt" => bits(a.sqrt()),
        b"class" => Some(match a.classify() {
            FpCategory::Nan => Word::ONE,
            FpCategory::Zero => Word::ZERO,
            c => {
                let size = Word::new(match c {
                    FpCategory::Infinite => 4,
                    FpCategory::Normal => 3,
                    _ => 2,
                });
                if a < Float::ZERO { -size } else { size }
            }
        }),
        b"fromw" => bits(Float::from_word(w[0])),
        b"tow" => Some(a.to_word()),
        b"towr" => Some(a.to_word_round()),
        b"add" => bits(a + b),
        b"sub" => bits(a - b),
        b"mul" => bits(a * b),
        b"div" => bits(a / b),
        b"min" => bits(a.min(b)),
        b"max" => bits(a.max(b)),
        b"cmp" => Some(match a.total_cmp(&b) {
            Ordering::Less => -Word::ONE,
            Ordering::Equal => Word::ZERO,
            Ordering::Greater => Word::ONE,
        }),
        b"eq" => Some(kleene(a, b, a == b)),
        b"lt" => Some(kleene(a, b, a < b)),
        b"le" => Some(kleene(a, b, a <= b)),
        b"fma" => bits(a.mul_add(b, f(2)?)),
        _ => None,
    }
}

fn run() -> io::Result<()> {
    let mut out = Vec::new();
    let mut text = Vec::new();
    io::stdin().read_to_end(&mut text)?;
    for line in text.split(|&c| c == b'\n').filter(|l| !l.is_empty()) {
        let mut parts = line.split(|&c| c == b' ');
        let op = parts.next().unwrap_or(b"");
        let mut w = [Word::ZERO; 3];
        let mut n = 0;
        for p in parts {
            if let (Some(slot), Some(v)) = (w.get_mut(n), word(p)) {
                *slot = v;
                n += 1;
            }
        }
        if op == b"show" && n == 1 {
            Float::from_trits(w[0]).write_decimal(&mut |d: &[u8]| out.extend_from_slice(d));
            out.push(b'\n');
            continue;
        }
        match answer(op, &w[..n]) {
            Some(r) => r.write_decimal(&mut |d: &[u8]| out.extend_from_slice(d)),
            None => out.extend_from_slice(b"?"),
        }
        out.push(b'\n');
    }
    io::stdout().write_all(&out)
}
