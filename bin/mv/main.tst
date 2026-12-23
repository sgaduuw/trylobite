// mv FROM TO, mv FROM... DIR: give file or directory FROM the name TO,
// replacing a file of that name, or move each FROM into directory DIR
// under its own last name, as Unix's mv does. A rename in the file
// server (FS_RENAME), so nothing is copied. Exit with 0, or with 1 if
// anything fails (said on standard error).

use layout::E_BUSY;
use layout::E_EXIST;
use layout::E_INVAL;
use layout::E_ISDIR;
use layout::E_NAMETOOLONG;
use layout::PATH_MAX;
use trystd::env;
use trystd::error;
use trystd::fs;
use trystd::io;

// Say why `from` was not moved: what a rename refuses, as what it would
// have done.
fn failed(old: [Tryte], e: Word) {
    match e {
        E_INVAL => error::because("mv", old, "cannot move there"),
        E_ISDIR => error::because("mv", old, "would replace a directory"),
        E_EXIST => error::because("mv", old, "would replace what is there"),
        E_BUSY => error::because("mv", old, "in use"),
        _ => error::complain("mv", old, e),
    }
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let last = args.count() - 1;
    if last < 2 {
        io::eprint("usage: mv FROM TO, or mv FROM... DIR");
        return 1;
    }
    let to = args.at(last);
    let dir = fs::is_dir(to);
    if !dir && last > 2 {
        error::because("mv", to, "not a directory");
        return 1;
    }
    let mut status = 0;
    let mut buf: [Tryte; PATH_MAX] = [0; PATH_MAX];
    for i in 1..last {
        let done = if !dir {
            fs::rename(args.at(i), to)
        } else {
            match fs::into(inout buf[..], to, args.at(i)) {
                Some(n) => fs::rename(args.at(i), buf[..n]),
                None => Err(E_NAMETOOLONG),
            }
        };
        if let Err(e) = done {
            failed(args.at(i), e);
            status = 1;
        }
    }
    status
}
