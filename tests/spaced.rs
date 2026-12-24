//! spaced PID N SPIN MS: after MS ms, send PID SIGTERM up to N times, with
//! SPIN turns of a loop between: signals close together, for tests/test_logd.py.
#![no_std]

use core::sync::atomic::{AtomicU32, Ordering};
use trynum::Word;
use trystd::prelude::*;
use trystd::sys::word;
use trystd::time::Duration;
use trystd::{signal, thread};

trystd::main!(run);

static TURNS: AtomicU32 = AtomicU32::new(0);

fn number(s: &str) -> Word {
    s.bytes().fold(Word::ZERO, |n, b| n * Word::new(10) + Word::from(b - b'0'))
}

fn run() -> io::Result<()> {
    let a: Vec<Word> = env::args().skip(1).map(number).collect();
    thread::sleep(Duration::from_millis(a[3]));
    let mut n = Word::ZERO;
    while n < a[1] && signal::kill(a[0], word::SIGTERM).is_ok() {
        n += Word::ONE;
        let mut i = Word::ZERO;
        while i < a[2] {
            TURNS.fetch_add(1, Ordering::Relaxed);
            i += Word::ONE;
        }
    }
    sayln!("sent ", n);
    Ok(())
}
