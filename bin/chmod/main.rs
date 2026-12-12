//! chmod MODE FILE...: give each FILE the permissions MODE, in octal
//! (755, 0644, 4755 for a setuid program), as Unix's chmod with a
//! numeric mode. Only a file's owner, or root, may. Exit with 0, or
//! with 1 if one cannot be changed (said on standard error).
#![no_std]

use trystd::fs::{self, Permissions};
use trynum::Word;
use trystd::prelude::*;

trystd::main!(run);

fn run() -> Word {
    let mut args = env::args().skip(1);
    let mode = args.next().and_then(octal);
    let (Some(mode), true) = (mode, args.len() > 0) else {
        Line::new().str("usage: chmod MODE FILE... (MODE in octal, such as 644)").eprint();
        return Word::new(2);
    };
    let mut status = Word::ZERO;
    for file in args {
        if let Err(e) = fs::set_permissions(file, Permissions::from_mode_w(mode)) {
            Line::new().str("chmod: ").str(file).str(": ").error(&e).eprint();
            status = Word::ONE;
        }
    }
    status
}

fn octal(s: &str) -> Option<Word> {
    if s.is_empty() || s.len() > 4 || !s.bytes().all(|b| (b'0'..=b'7').contains(&b)) {
        return None;
    }
    let n = s.bytes().fold(Word::ZERO, |n, b| n * Word::new(8) + Word::from(b - b'0'));
    (n <= Word::new(0o7777)).then_some(n)
}
