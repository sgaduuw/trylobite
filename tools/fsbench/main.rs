//! fsbench: the guest side of the file server's workloads, which
//! tools/fsbench.py times (#201's, kept since #222):
//!
//!     fsbench create DIR N    make N empty files in DIR, n0000 and on
//!     fsbench lookup DIR N    stat N of DIR/n0000 to DIR/n1999, chosen by
//!                             a fixed sequence, so every run and every
//!                             tree asks for the same names in the same order
//!     fsbench                 nothing: the run the others are net of
//!
//! Each says how many it did, which tools/fsbench.py checks, and exits 1
//! at the first call that fails.
#![no_std]

use trynum::Word;
use trystd::prelude::*;

trystd::main!(run);

/// How many names the lookups choose from: tools/fsbench.py's /many.
const MANY_W: Word = Word::new(2_000);

fn run() -> Word {
    let mut args = env::args().skip(1);
    let (Some(what), Some(dir), Some(n)) = (args.next(), args.next(), args.next()) else {
        return Word::ZERO; // the baseline: a program that exits at once
    };
    let Ok(n) = n.parse::<usize>() else {
        esayln!("fsbench: not a count: ", n);
        return Word::ONE;
    };
    let mut path = [0u8; 64];
    let mut done = 0;
    // A fixed linear congruential sequence over words: the same names on
    // every run, with no call to the machine's random source.
    let mut x = Word::new(201);
    while done < n {
        let k = if what == "lookup" {
            x = (x * Word::new(1_103_515) + Word::new(12_345)).rem_euclid(Word::new(2_000_003));
            x.rem_euclid(MANY_W).to_usize().unwrap_or(0)
        } else {
            done
        };
        let Some(p) = name(&mut path, dir, k) else {
            esayln!("fsbench: path too long: ", dir);
            return Word::ONE;
        };
        let r = if what == "create" { fs::File::create(p).map(drop) } else { fs::metadata(p).map(drop) };
        if let Err(e) = r {
            esayln!("fsbench: ", what, " ", done, ": ", &e);
            return Word::ONE;
        }
        done += 1;
    }
    sayln!(what, " ", done);
    Word::ZERO
}

/// `dir/nKKKK` in `buf`, if it fits.
fn name<'a>(buf: &'a mut [u8; 64], dir: &str, k: usize) -> Option<&'a [u8]> {
    let end = dir.len() + 6;
    if end > buf.len() {
        return None;
    }
    buf[..dir.len()].copy_from_slice(dir.as_bytes());
    buf[dir.len()] = b'/';
    buf[dir.len() + 1] = b'n';
    let mut v = k;
    for at in (dir.len() + 2..end).rev() {
        buf[at] = b'0' + (v % 10) as u8;
        v /= 10;
    }
    Some(&buf[..end])
}
