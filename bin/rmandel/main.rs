//! rmandel: the Mandelbrot set in characters, worked out in trynum's
//! Float, the machine's own ternary floats (detrytus isa.md 7.11), each
//! operation one instruction, rounded to nearest.
#![no_std]

use trynum::{Float, Word};
use trystd::prelude::*;

trystd::main!(run);

const COLS: usize = 40;
const ROWS: usize = 13;
const STEPS: usize = 24;

/// The float nearest `n`, a small count.
fn float(n: usize) -> Float {
    Float::from_word(Word::from_usize(n).unwrap_or(Word::ZERO))
}

/// `n` tenths, as the nearest float to n / 10 (Float has no literals).
fn tenths(n: usize) -> Float {
    float(n) / float(10)
}

/// How many steps z = z² + c takes to leave the circle of radius 2,
/// up to STEPS.
fn escape(cr: Float, ci: Float) -> usize {
    let (two, four) = (float(2), float(4));
    let (mut zr, mut zi) = (Float::ZERO, Float::ZERO);
    for n in 0..STEPS {
        let (rr, ii) = (zr * zr, zi * zi);
        if rr + ii > four {
            return n;
        }
        zi = two * zr * zi + ci;
        zr = rr - ii + cr;
    }
    STEPS
}

fn run() -> io::Result<()> {
    let shades = b" .:-=+*%#@";
    let mut line = [0u8; COLS + 1];
    for row in 0..ROWS {
        let ci = tenths(12) - tenths(24) * float(row) / float(ROWS - 1);
        for col in 0..COLS {
            let cr = -tenths(21) + tenths(28) * float(col) / float(COLS - 1);
            let n = escape(cr, ci);
            line[col] = if n == STEPS {
                b'@'
            } else {
                shades[(n * (shades.len() - 1) / STEPS).min(shades.len() - 2)]
            };
        }
        line[COLS] = b'\n';
        io::stdout().write_all(&line)?;
    }
    Ok(())
}
