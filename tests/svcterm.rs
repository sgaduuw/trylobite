//! svcterm [-i]: a service for tests/test_svctl.py that can be told
//! things. With `-i` it ignores SIGTERM, so only SIGKILL ends it: the
//! service svcd must kill after its grace. It says `svcterm hup` on
//! every SIGHUP (what `svctl reload` sends), and otherwise sleeps.
#![no_std]

use trynum::Word;
use trystd::prelude::*;
use trystd::signal::{self, Handler};
use trystd::thread;

trystd::main!(run);

fn hup(_: Word) {
    let _ = Line::new().str("svcterm hup").print();
}

fn run() -> i32 {
    if signal::signal(signal::SIGHUP, Handler::Catch(hup)).is_err() {
        return 1;
    }
    if env::args().nth(1) == Some("-i") && signal::signal(signal::SIGTERM, Handler::Ignore).is_err() {
        return 1;
    }
    loop {
        // Asleep, not spinning: a caught signal ends a sleep early, and the
        // loop sleeps again.
        thread::sleep_ticks(1_000_000);
    }
}
