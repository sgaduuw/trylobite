//! svcsay WORD...: a service that says things, for tests/test_svcd_log.py.
//! In order:
//!   out:TEXT   TEXT and a newline on standard output
//!   err:TEXT   the same on standard error
//!   many:N     lines `line 1` to `line N`, 20 characters each, on standard
//!              error
//!   fds        the descriptors it was started with, on standard error
//!   env        its environment, on standard error
//!   sleep:T    wait T ticks
//!   crash      end as killed by a signal, as a fault would
#![no_std]

use trynum::Word;
use trystd::fs::is_open;
use trystd::prelude::*;
use trystd::sys::{self, word};

trystd::main!(run);

fn run() -> Word {
    for arg in env::args().skip(1) {
        let (what, rest) = arg.split_once(':').unwrap_or((arg, ""));
        let number = rest.parse::<usize>().unwrap_or(0);
        let mut line = Line::new();
        match what {
            "out" => {
                let _ = line.str(rest).print();
                continue;
            }
            "err" => {
                line.str(rest);
            }
            "many" => {
                for n in 1..=number {
                    let mut line = Line::new();
                    line.str("line ").emit(n);
                    while line.as_bytes().len() < 20 {
                        line.byte(b'.');
                    }
                    line.eprint();
                }
                continue;
            }
            "fds" => {
                line.str("fds");
                for fd in (0..sys::NDESC).map(|fd| Word::new(fd.into())) {
                    if is_open(fd) {
                        line.byte(b' ').emit(fd);
                    }
                }
            }
            "env" => {
                line.str("env");
                for (name, value) in env::vars_bytes() {
                    line.byte(b' ').bytes(&name).byte(b'=').bytes(&value);
                }
            }
            "sleep" => {
                thread::sleep_ticks(sys::len(number));
                continue;
            }
            "crash" => {
                let _ = signal::raise(word::SIGKILL);
                continue;
            }
            _ => return Word::ONE,
        }
        line.eprint();
    }
    Word::ZERO
}
