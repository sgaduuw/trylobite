//! Arithmetic, $((SUM)): whole numbers of a double word (54 trits, about
//! ±2.9 × 10^25) with C's operators and precedence: unary - + ! ~, then
//! * / %, + -, << >>, < <= > >=, == !=, &, ^, |, &&, ||, and
//! parentheses. The trit operators work on trits, not bits (#223): & |
//! and ^ are Kleene AND, OR and exclusive or trit by trit, ~ is Kleene
//! NOT (negation), and << >> shift by trits, so 7 << 2 is 63
//! (docs/kernel.md, The shell). A name is its variable's value, read as
//! a number, 0 if it is unset or empty; NAME = SUM sets it. Division by
//! 0 is an error, and so is anything that is not a sum: the shell says
//! so and the value is 0.

use trynum::{DWord, Word};
use trystd::prelude::*;

use crate::Shell;
use crate::builtin::parse_dword;
use crate::expand::number_d;
use crate::out::Out;

struct Sum<'a> {
    text: &'a [u8],
    at: usize,
    failed: Option<&'static [u8]>,
}

impl Shell {
    /// The value of `sum`, its $ expansions done already, in decimal.
    pub fn arith(&mut self, sum: &[u8]) -> Vec<u8> {
        let mut s = Sum { text: sum, at: 0, failed: None };
        let v = self.assign(&mut s);
        s.blanks();
        if s.failed.is_none() && s.at < sum.len() {
            s.failed = Some(b"not a sum");
        }
        if let Some(why) = s.failed {
            Out::err().b(b"sh: $((").b(sum).b(b")): ").b(why).nl();
            return b"0".to_vec();
        }
        number_d(v)
    }

    /// NAME = SUM, or a sum.
    fn assign(&mut self, s: &mut Sum) -> DWord {
        s.blanks();
        let start = s.at;
        let name = s.name();
        s.blanks();
        if !name.is_empty() && s.peek() == Some(b'=') && s.text.get(s.at + 1) != Some(&b'=') {
            s.at += 1;
            let v = self.assign(s);
            let name = name.to_vec();
            self.vars.set(&name, &number_d(v));
            return v;
        }
        s.at = start;
        self.binary(s, 0)
    }

    /// Operators of precedence `min` and above, left to right.
    fn binary(&mut self, s: &mut Sum, min: u8) -> DWord {
        let mut left = self.unary(s);
        loop {
            s.blanks();
            let Some((op, prec, len)) = s.operator() else { return left };
            if prec < min {
                return left;
            }
            s.at += len;
            // && and || skip the right side's assignments when settled.
            let right = self.binary(s, prec + 1);
            left = match op {
                b"*" => left.wrapping_mul(right),
                b"/" | b"%" => {
                    if right == DWord::ZERO {
                        s.failed.get_or_insert(b"division by 0");
                        DWord::ZERO
                    } else if op == b"/" {
                        left / right
                    } else {
                        left % right
                    }
                }
                b"+" => left.wrapping_add(right),
                b"-" => left.wrapping_sub(right),
                b"<<" => shift(left, right),
                b">>" => shift(left, -right),
                b"<" => truth(left < right),
                b"<=" => truth(left <= right),
                b">" => truth(left > right),
                b">=" => truth(left >= right),
                b"==" => truth(left == right),
                b"!=" => truth(left != right),
                b"&" => left.tmin(right),
                // Kleene exclusive or: (a | b) & ~(a & b).
                b"^" => left.tmax(right).tmin(-left.tmin(right)),
                b"|" => left.tmax(right),
                b"&&" => truth(left != DWord::ZERO && right != DWord::ZERO),
                _ => truth(left != DWord::ZERO || right != DWord::ZERO),
            };
        }
    }

    fn unary(&mut self, s: &mut Sum) -> DWord {
        s.blanks();
        match s.peek() {
            Some(b'-') => {
                s.at += 1;
                -self.unary(s)
            }
            Some(b'+') => {
                s.at += 1;
                self.unary(s)
            }
            Some(b'!') => {
                s.at += 1;
                truth(self.unary(s) == DWord::ZERO)
            }
            Some(b'~') => {
                // Kleene NOT: each trit negated, which is the number's
                // negation.
                s.at += 1;
                -self.unary(s)
            }
            Some(b'(') => {
                s.at += 1;
                let v = self.assign(s);
                s.blanks();
                if s.peek() == Some(b')') {
                    s.at += 1;
                } else {
                    s.failed.get_or_insert(b"a ( is not closed");
                }
                v
            }
            Some(c) if c.is_ascii_digit() => {
                let mut v = DWord::ZERO;
                while let Some(c) = s.peek().filter(u8::is_ascii_digit) {
                    v = v.wrapping_mul(DWord::from(Word::new(10))).wrapping_add(DWord::from(Word::from(c - b'0')));
                    s.at += 1;
                }
                v
            }
            Some(c) if c.is_ascii_alphabetic() || c == b'_' => {
                let name = s.name();
                let value = self.vars.get(&name).unwrap_or(b"").to_vec();
                let text = value.trim_ascii();
                if text.is_empty() {
                    return DWord::ZERO;
                }
                match parse_dword(text) {
                    Some(v) => v,
                    None => {
                        s.failed.get_or_insert(b"a variable is not a number");
                        DWord::ZERO
                    }
                }
            }
            _ => {
                s.failed.get_or_insert(b"not a sum");
                DWord::ZERO
            }
        }
    }
}

/// 1 for true, 0 for false, as C's comparisons give.
fn truth(b: bool) -> DWord {
    if b { DWord::ONE } else { DWord::ZERO }
}

/// `v` shifted left by `n` trits, right for a negative `n`, as the
/// machine's `wsh` takes its count; a count past a double word's 54
/// trits leaves 0.
fn shift(v: DWord, n: DWord) -> DWord {
    let far = 54;
    let trits = |n: DWord| n.to_word().and_then(Word::to_u32).unwrap_or(far);
    if n < DWord::ZERO { v.shr_trits(trits(-n)) } else { v.shl_trits(trits(n)) }
}

impl<'a> Sum<'a> {
    fn peek(&self) -> Option<u8> {
        self.text.get(self.at).copied()
    }

    fn blanks(&mut self) {
        while matches!(self.peek(), Some(b' ' | b'\t' | b'\n')) {
            self.at += 1;
        }
    }

    fn name(&mut self) -> &'a [u8] {
        let start = self.at;
        if self.peek().is_some_and(|c| c.is_ascii_alphabetic() || c == b'_') {
            while self.peek().is_some_and(|c| c.is_ascii_alphanumeric() || c == b'_') {
                self.at += 1;
            }
        }
        &self.text[start..self.at]
    }

    /// The binary operator here: its text, precedence and length.
    fn operator(&self) -> Option<(&'static [u8], u8, usize)> {
        const OPS: &[(&[u8], u8)] = &[
            (b"||", 1),
            (b"&&", 2),
            (b"==", 6),
            (b"!=", 6),
            (b"<=", 7),
            (b">=", 7),
            (b"<<", 8),
            (b">>", 8),
            (b"|", 3),
            (b"^", 4),
            (b"&", 5),
            (b"<", 7),
            (b">", 7),
            (b"+", 9),
            (b"-", 9),
            (b"*", 10),
            (b"/", 10),
            (b"%", 10),
        ];
        let rest = &self.text[self.at..];
        OPS.iter().find(|(op, _)| rest.starts_with(op)).map(|&(op, p)| (op, p, op.len()))
    }
}
