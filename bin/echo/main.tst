// echo: say the arguments after the command on standard output, a space
// between each and a newline after, as Unix's echo does; exit with 0,
// or with 1 if output fails.

use trystd::env;
use trystd::io;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut out = io::Out::to(io::STDOUT);
    for i in 1..args.count() {
        if i > 1 {
            out.put(' ');
        }
        out.str(args.at(i));
    }
    if out.line().is_ok() { 0 } else { 1 }
}
