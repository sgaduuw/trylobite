//! dropwrite MODE PATH: open PATH for append as root, then change who
//! the process is and write through that same descriptor.
//!   drop: give up root (setuid 7) then write
//!   bounce: be uid 7 for one open call, be root again, then write
#![no_std]

use trynum::Word;
use trystd::fs::OpenOptions;
use trystd::prelude::*;
use trystd::users;

trystd::main!(run);

fn run() -> Word {
    let mut args = env::args().skip(1);
    let (Some(mode), Some(path)) = (args.next(), args.next()) else { return Word::new(2) };
    let Ok(mut f) = OpenOptions::new().write(true).append(true).open(path) else { return Word::new(3) };
    if mode == "drop" {
        if users::setgid_w(Word::new(7)).and_then(|_| users::setuid_w(Word::new(7))).is_err() {
            return Word::new(4);
        }
    } else {
        if users::setresuid_w(None, Some(Word::new(7)), None).is_err() {
            return Word::new(4);
        }
        let _ = OpenOptions::new().read(true).open("/bin/id");
        if users::setresuid_w(None, Some(Word::ZERO), None).is_err() {
            return Word::new(6);
        }
    }
    match f.write_all(b"x") {
        Ok(()) => Word::ZERO,
        Err(_) => Word::new(5),
    }
}
