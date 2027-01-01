// mkmode [-d] OCTAL PATH: make a file, or with -d a directory, at PATH,
// where there is none yet (a file there would keep its mode), with the mode
// OCTAL (less the umask): how the tests of the umask and of setgid make
// something with a mode the shell's own tools never ask for.

use trystd::env;
use trystd::error;
use trystd::fs;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let dir = args.at(1).same("-d");
    let first = if dir { 2 } else { 1 };
    let mode = env::number(args.at(first), 8, 4).unwrap();
    let path = args.at(first + 1);
    let made = if dir {
        fs::make_dir_as(path, mode)
    } else {
        fs::create_as(path, mode).map(fn(_) ())
    };
    match made {
        Ok(_) => 0,
        Err(e) => {
            error::complain("mkmode", path, e);
            1
        }
    }
}
