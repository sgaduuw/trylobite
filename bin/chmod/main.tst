// chmod MODE FILE...: give each FILE the permissions MODE, in octal
// (755, 0644, 4755 for a setuid program), as Unix's chmod with a
// numeric mode. Only a file's owner, or root, may. Exit with 0, with 1
// if one cannot be changed, or with 2 for a MODE that is not one or no
// FILE (each said on standard error).

use trystd::env;
use trystd::error;
use trystd::fs;
use trystd::io;

fn usage() -> Word {
    io::eprint("usage: chmod MODE FILE... (MODE in octal, such as 644)");
    2
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    if args.count() < 3 {
        return usage();
    }
    // Four octal digits cannot pass MODE_MAX, 0o7777.
    let mode = match env::number(args.at(1), 8, 4) {
        Some(m) => m,
        None => return usage(),
    };
    let mut status = 0;
    for i in 2..args.count() {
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
