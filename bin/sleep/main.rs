//! sleep TICKS | sleep TIME: wait, then exit with 0. A bare number is
//! ticks of the machine's clock, one per step (detrytus
//! docs/platform.md, Time); a number with a unit, `s`, `ms` or `us`
//! (`sleep 2s`, `sleep 1.5s`, `sleep 250ms`), is real time, as Unix's
//! sleep waits seconds, measured by the monotonic clock. Exit with 2 for
//! no number or a bad one.
#![no_std]

use trynum::Word;
use trystd::prelude::*;
use trystd::thread;
use trystd::time::Duration;

trystd::main!(run);

fn run() -> Word {
    let mut args = env::args().skip(1);
    let arg = match (args.next(), args.next()) {
        (Some(a), None) => a,
        _ => return usage(),
    };
    // Whole numbers of at most 9 digits.
    let digits = arg.bytes().take_while(|b| b.is_ascii_digit()).count();
    let (whole, rest) = arg.split_at(digits);
    if whole.is_empty() || whole.len() > 9 {
        return usage();
    }
    let ten = Word::new(10);
    let n = whole.bytes().fold(Word::ZERO, |t, b| t * ten + Word::from(b - b'0'));
    if rest.is_empty() {
        thread::sleep_ticks_w(n);
        return Word::ZERO;
    }
    let (fraction, unit) = match rest.strip_prefix('.') {
        Some(r) => {
            let k = r.bytes().take_while(|b| b.is_ascii_digit()).count();
            if k == 0 {
                return usage();
            }
            r.split_at(k)
        }
        None => ("", rest),
    };
    let (per, in_second) = match unit {
        "s" => (Word::new(1_000_000_000), Word::ONE),
        "ms" => (Word::new(1_000_000), Word::new(1_000)),
        "us" => (Word::new(1_000), Word::new(1_000_000)),
        _ => return usage(),
    };
    let mut nanos = n % in_second * per;
    let mut part = per;
    for b in fraction.bytes() {
        part = part / ten;
        nanos = nanos + Word::from(b - b'0') * part;
    }
    thread::sleep(Duration::new(n / in_second, nanos));
    Word::ZERO
}

fn usage() -> Word {
    Line::new().str("usage: sleep TICKS | sleep NUMBER{s|ms|us}").eprint();
    Word::new(2)
}
