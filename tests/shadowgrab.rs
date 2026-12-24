//! shadowgrab: try, as whoever runs it, to get the new /etc/shadow open for
//! writing while passwd (setuid root) has it, under either name it has in
//! turn, and once passwd has renamed it over /etc/shadow, write through that
//! descriptor. Says
//! `shadowgrab: held` if it ever got one, `shadowgrab: refused` if it was
//! only ever refused one, and `shadowgrab: missed` if /etc/shadow was
//! replaced and it never saw the file: how tests/test_login.py checks that
//! the new shadow is never a file its caller may write.
#![no_std]

use trynum::Word;
use trystd::fs::{self, OpenOptions};
use trystd::io::ErrorKind;
use trystd::prelude::*;

trystd::main!(run);

const SHADOW: &str = "/etc/shadow";

fn run() -> Word {
    let Ok(before) = fs::metadata(SHADOW) else {
        Line::new().str("shadowgrab: no /etc/shadow").eprint();
        return Word::new(2);
    };
    let before = before.ino();
    // passwd's file has its process number, one of the next after this, and
    // then the lock's name.
    let mut names = [Line::new(), Line::new(), Line::new(), Line::new()];
    names[3].str("/etc/shadow.lock");
    let mut number = process::id();
    for name in &mut names[..3] {
        number += Word::ONE;
        name.str("/etc/shadow.").emit(number);
    }
    let mut seen = false;
    loop {
        for new in &names {
            match OpenOptions::new().write(true).open(new.as_bytes()) {
                Ok(mut f) => {
                    // Held. Wait for passwd to rename it over /etc/shadow,
                    // then write: the descriptor was checked once, at open.
                    while names
                        .iter()
                        .any(|name| fs::metadata(name.as_bytes()).is_ok())
                    {}
                    let _ = f.write_all(b"root::\n");
                    sayln!("shadowgrab: held");
                    return Word::ZERO;
                }
                Err(e) => seen |= e.kind() == ErrorKind::PermissionDenied,
            }
        }
        if fs::metadata(SHADOW).is_ok_and(|now| now.ino() != before) {
            sayln!("shadowgrab: ", if seen { "refused" } else { "missed" });
            return Word::ZERO;
        }
    }
}
