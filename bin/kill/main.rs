//! kill [-SIGNAL] PID... and kill -l: send each process named a signal,
//! SIGTERM unless one is given, by name (-INT, -SIGINT, -s INT) or
//! number (-9), as Unix's kill does. Any process but init, since there
//! are no users to tell apart; a server that ends is started again by
//! init. -l lists the signals. Exit with 0, with 1 if a process could
//! not be signalled (said on standard error), or with 2 for a bad
//! signal or process number. In Rust, over trystd's signal.
#![no_std]

use trynum::Word;
use trystd::io::form::Right;
use trystd::prelude::*;
use trystd::signal;
use trystd::sys::{self, word};

trystd::main!(run);

fn usage() -> Word {
    esayln!("usage: kill [-SIGNAL] PID... | kill -l");
    Word::new(2)
}

/// The number `s` writes in decimal: a few digits, no sign.
fn number(s: &str) -> Option<Word> {
    if s.is_empty() || s.len() > 6 || !s.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    Some(s.bytes().fold(Word::ZERO, |n, b| n * Word::new(10) + Word::from(b - b'0')))
}

/// The signal an option names: a number or a name.
fn parse_signal(s: &str) -> Option<Word> {
    match number(s) {
        Some(n) => (n < word::NSIG).then_some(n),
        None => signal::by_name_w(s),
    }
}

fn run() -> Word {
    let args: Vec<&str> = env::args().skip(1).collect();
    let mut sig = word::SIGTERM;
    let mut rest = &args[..];
    match rest.first().copied() {
        Some("-l") => {
            // Every signal by number, as signal::NAMES lists them.
            let mut n = Word::ONE;
            while n < word::NSIG {
                if let Some(name) = signal::name_w(n) {
                    sayln!(Right(n, 2), " ", name);
                }
                n += Word::ONE;
            }
            return Word::ZERO;
        }
        Some("-s") => {
            let Some(s) = rest.get(1).and_then(|s| parse_signal(s)) else {
                return usage();
            };
            sig = s;
            rest = &rest[2..];
        }
        Some(opt) if opt.len() > 1 && opt.starts_with('-') => {
            let Some(s) = parse_signal(&opt[1..]) else {
                esayln!("kill: ", opt, ": no such signal");
                return Word::new(2);
            };
            sig = s;
            rest = &rest[1..];
        }
        _ => {}
    }
    if rest.is_empty() {
        return usage();
    }
    let mut code = Word::ZERO;
    for &arg in rest {
        let Some(pid) = number(arg) else {
            return usage();
        };
        if let Err(e) = signal::kill_w(pid, sig) {
            let why = match e.raw_os_error() {
                Some(sys::E_NOPROC) => "no such process",
                Some(sys::E_PERM) => "not allowed",
                _ => "cannot signal it",
            };
            esayln!("kill: ", arg, ": ", why);
            code = Word::ONE;
        }
    }
    code
}
