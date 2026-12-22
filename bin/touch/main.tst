// touch FILE...: make each FILE that is not there yet, empty, and set
// the access and modification times of each one to now, as Unix's
// touch does. Exit with 0, or with 1 if one cannot be made or changed
// (said on standard error).

use trystd::env;
use trystd::error;
use trystd::fs;
use trystd::io;

fn touch(name: Word) -> Result[Word, Word] {
    let fd = fs::create(name)?;
    fs::close(fd);
    fs::touch_now(name)
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    if args.count <= 1 {
        let mut o = io::out(io::STDERR);
        o.str("usage: touch FILE...");
        let _ = o.line();
        return 1;
    }
    let mut status = 0;
    for i in 1..args.count {
        match touch(args.at(i)) {
            Ok(_) => {}
            Err(e) => {
                error::complain("touch", args.at(i), e);
                status = 1;
            }
        }
    }
    status
}
