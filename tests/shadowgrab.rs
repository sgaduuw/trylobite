//! shadowgrab: try, as whoever runs it, to get /etc/shadow.new open for
//! writing while passwd (setuid root) has it, and once passwd has renamed
//! it over /etc/shadow, write through that descriptor. Says
//! `shadowgrab: held` if it ever got one, `shadowgrab: refused` if
//! /etc/shadow was replaced without it: how tests/test_login.py checks
//! that the new shadow is never a file its caller may write.
#![no_std]

use trynum::Word;
use trystd::fs::{self, OpenOptions};
use trystd::prelude::*;

trystd::main!(run);

const NEW: &str = "/etc/shadow.new";
const SHADOW: &str = "/etc/shadow";

fn run() -> Word {
    let Ok(before) = fs::metadata(SHADOW) else {
        Line::new().str("shadowgrab: no /etc/shadow").eprint();
        return Word::new(2);
    };
    let before = before.ino_w();
    loop {
        if let Ok(mut f) = OpenOptions::new().write(true).open(NEW) {
            // Held. Wait for passwd to rename it over /etc/shadow, then
            // write: the descriptor was checked once, at open.
            while fs::metadata(NEW).is_ok() {}
            let _ = f.write_all(b"root::\n");
            sayln!("shadowgrab: held");
            return Word::ZERO;
        }
        if let Ok(now) = fs::metadata(SHADOW) {
            if now.ino_w() != before {
                sayln!("shadowgrab: refused");
                return Word::ZERO;
            }
        }
    }
}
