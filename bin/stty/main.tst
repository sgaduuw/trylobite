// stty size: say the console's size as Unix's `stty size` does, the
// rows, a space and the columns of the terminal behind standard input
// (IO_WINSIZE). Exit with 0; with 1 when standard input is not the
// console or the machine does not know the size (run at a terminal, or
// with detrytus run --console-size), or output fails; with 2 for
// anything but `size`.

use trystd::env;
use trystd::io;
use trystd::io::Out;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    if args.count() != 2 || !args.at(1).same("size") {
        io::eprint("usage: stty size");
        return 2;
    }
    match io::terminal_size(io::STDIN) {
        Some((rows, columns)) => {
            let mut out = Out::to(io::STDOUT);
            write(inout out, "{} {}", rows, columns);
            if out.line().is_ok() { 0 } else { 1 }
        }
        None => {
            io::eprint("stty: the console's size is not known");
            1
        }
    }
}
