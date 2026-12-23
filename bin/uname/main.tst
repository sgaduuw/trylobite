// uname [-a]: say the system's name on standard output, as Unix's
// uname does; with -a also the kernel's version and the machine. Exit
// with 0, with 1 if output fails, or with 2 for an argument it does not
// know (said on standard error).

use trystd::env;
use trystd::io;
use trystd::os;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut out = io::Out::to(io::STDOUT);
    out.str("trylobite");
    if args.count() > 1 {
        if args.count() > 2 || !args.at(1).same("-a") {
            io::eprint("usage: uname [-a]");
            return 2;
        }
        out.put(' ');
        let info = os::info();
        out.str(info.release());
        out.str(" detrytus");
    }
    if out.line().is_ok() { 0 } else { 1 }
}
