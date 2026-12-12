//! Float against tests/ternary_float.py, an exact model of detrytus
//! isa.md 7.11 in Python fractions: every line of floats.txt is an
//! operation, its operands and the model's answer, as words. The machine
//! is held to the same file (tests/test_float.py, through tests/rfloat.rs),
//! so the host and detrytus agree wherever the file looks.

use std::cmp::Ordering;

use trynum::{Float, Word};

const CASES: &str = include_str!("floats.txt");

fn word(text: &str) -> Word {
    Word::from_i64(text.parse().expect("a number")).expect("a word")
}

fn float(text: &str) -> Float {
    Float::from_trits(word(text))
}

fn trit(b: bool) -> i64 {
    if b { 1 } else { -1 }
}

/// An `Option<Ordering>`'s predicate as `feq`, `flt` or `fle` gives it.
fn kleene(o: Option<Ordering>, holds: fn(Ordering) -> bool) -> i64 {
    o.map_or(0, |o| trit(holds(o)))
}

/// A float in decimal, through Float::write_decimal.
fn shown(x: Float) -> String {
    let mut text = String::new();
    let mut calls = 0;
    x.write_decimal(&mut |b: &[u8]| {
        text.push_str(std::str::from_utf8(b).expect("ASCII"));
        calls += 1;
    });
    assert_eq!(calls, 1, "one call");
    text
}

fn answer(op: &str, a: &[&str]) -> String {
    if op == "show" {
        return shown(float(a[0]));
    }
    number(op, a).to_string()
}

fn number(op: &str, a: &[&str]) -> i64 {
    let f = |i: usize| float(a[i]);
    let bits = |x: Float| x.to_trits().to_i64();
    let ordering = |o: Ordering| o as i64;
    match op {
        "sqrt" => bits(f(0).sqrt()),
        "class" => match f(0).classify() {
            std::num::FpCategory::Nan => 1,
            std::num::FpCategory::Zero => 0,
            c => {
                let size = match c {
                    std::num::FpCategory::Infinite => 4,
                    std::num::FpCategory::Normal => 3,
                    _ => 2,
                };
                if f(0) < Float::ZERO { -size } else { size }
            }
        },
        "fromw" => bits(Float::from_word(word(a[0]))),
        "tow" => f(0).to_word().to_i64(),
        "towr" => f(0).to_word_round().to_i64(),
        "add" => bits(f(0) + f(1)),
        "sub" => bits(f(0) - f(1)),
        "mul" => bits(f(0) * f(1)),
        "div" => bits(f(0) / f(1)),
        "min" => bits(f(0).min(f(1))),
        "max" => bits(f(0).max(f(1))),
        "cmp" => ordering(f(0).total_cmp(&f(1))),
        "eq" => {
            let (x, y) = (f(0), f(1));
            if x.is_nan() || y.is_nan() {
                0
            } else {
                trit(x == y)
            }
        }
        "lt" => kleene(f(0).partial_cmp(&f(1)), Ordering::is_lt),
        "le" => kleene(f(0).partial_cmp(&f(1)), Ordering::is_le),
        "fma" => bits(f(0).mul_add(f(1), f(2))),
        _ => panic!("no operation {op}"),
    }
}

#[test]
fn every_case_is_the_models_answer() {
    let mut wrong = Vec::new();
    let mut n = 0;
    for line in CASES.lines().filter(|l| !l.starts_with('#')) {
        let parts: Vec<&str> = line.split(' ').collect();
        let (op, rest) = parts.split_first().expect("an operation");
        let (want, args) = rest.split_last().expect("an answer");
        let got = answer(op, args);
        if got != *want {
            wrong.push(format!("{line}: got {got}"));
        }
        n += 1;
    }
    assert!(n > 3000, "{n} cases");
    assert!(
        wrong.is_empty(),
        "{} of {n} wrong:\n{}",
        wrong.len(),
        wrong.join("\n")
    );
}

/// The comparisons through the operators, which the cases reach only
/// through partial_cmp: lt and le and their mirrors, NaN unordered.
#[test]
// The point is that a NaN is neither less nor not less than a number.
#[allow(clippy::neg_cmp_op_on_partial_ord)]
fn operators_compare_as_ieee() {
    let one = Float::ONE;
    let two = one + one;
    assert!(one < two && one <= two && two > one && two >= one && one <= one);
    assert!(one == one && one != two);
    let nan = Float::NAN;
    assert!(!(nan < one) && !(nan <= one) && !(nan > one) && !(nan >= one));
    assert!(nan != nan && nan.partial_cmp(&nan).is_none());
    assert!(Float::NEG_INFINITY < -two && Float::INFINITY > two);
}
