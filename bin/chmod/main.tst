// chmod MODE FILE...: give each FILE the permissions MODE, in octal
// (755, 0644, 4755 for a setuid program), as Unix's chmod with a
// numeric mode. Only a file's owner, or root, may. Exit with 0, with 1
// if one cannot be changed, or with 2 for a MODE that is not one or no
// FILE (each said on standard error).

use trystd::env;
use trystd::error;
use trystd::fs;
use trystd::io;

// The argument at `s` as a mode: one to four octal digits, which cannot
// pass MODE_MAX, 0o7777.
fn octal(s: Word) -> Option[Word] {
    let len = env::length(s);
    if len == 0 || len > 4 {
        return None;
    }
    let mut n = 0;
    for i in 0..len {
        let t = env::tryte(s, i);
        if t < '0' || t > '7' {
            return None;
        }
        n = n * 8 + (t as Word - '0' as Word);
    }
    Some(n)
}

fn usage() -> Word {
    io::eprint("usage: chmod MODE FILE... (MODE in octal, such as 644)");
    2
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    if args.count < 3 {
        return usage();
    }
    let mode = match octal(args.at(1)) {
        Some(m) => m,
        None => return usage(),
    };
    let mut status = 0;
    for i in 2..args.count {
        match fs::chmod(args.at(i), mode) {
            Ok(_) => {}
            Err(e) => {
                error::complain("chmod", args.at(i), e);
                status = 1;
            }
        }
    }
    status
}
