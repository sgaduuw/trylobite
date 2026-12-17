//! svcterm [-i]: a service for tests/test_svctl.py that can be told
//! things. With `-i` it ignores SIGTERM, so only SIGKILL ends it: the
//! service svcd must kill after its grace. It says `svcterm hup` on
//! every SIGHUP (what `svctl reload` sends), and otherwise sleeps.
#![no_std]

use trynum::Word;
use trystd::prelude::*;
use trystd::signal::{self, Handler};
use trystd::sys::word;
use trystd::thread;

trystd::main!(run);

fn hup(_: Word) {
    let _ = Line::new().str("svcterm hup").print();
}

fn run() -> Word {
    if signal::signal_w(word::SIGHUP, Handler::Catch(hup)).is_err() {
        return Word::ONE;
    }
    if env::args().nth(1) == Some("-i") && signal::signal_w(word::SIGTERM, Handler::Ignore).is_err() {
        return Word::ONE;
    }
    loop {
        // Asleep, not spinning: a caught signal ends a sleep early, and the
        // loop sleeps again.
        thread::sleep_ticks_w(Word::new(1_000_000));
    }
}
