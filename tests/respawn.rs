//! respawn: ignores SIGTERM, and starts /bin/sleep every tenth of a second,
//! saying what came of it: for tests/test_down.py.
#![no_std]

use trynum::Word;
use trystd::prelude::*;
use trystd::process::Command;
use trystd::signal::{self, Handler};
use trystd::sys::word;
use trystd::thread;

trystd::main!(run);

fn run() -> io::Result<()> {
    signal::signal(word::SIGTERM, Handler::Ignore)?;
    loop {
        match Command::new("/bin/sleep").arg("0").status() {
            Ok(_) => sayln!("respawn: started"),
            Err(e) => sayln!("respawn: ", &e),
        }
        thread::sleep_ticks(Word::new(100_000));
    }
}
