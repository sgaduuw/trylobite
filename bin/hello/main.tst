// hello: say hello on standard output, and exit with 0; with nothing
// there, exit with 1. The smallest program of bin/ that says anything.

use trystd::io;

pub fn run(argc: Word, argv: Word) -> Word {
    let mut out = io::Out::to(io::STDOUT);
    out.str("hello from a balanced-ternary machine");
    if out.line().is_ok() { 0 } else { 1 }
}
