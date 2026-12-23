// free: say how much memory there is, how much is in use and how much
// is free, in pages and in trytes, on standard output, as Unix's free
// does. In use is everything not free: the kernel, the program images,
// the kernel's log and every process's pages. Exit with 0, or with 1 if
// output fails.

use layout::PAGE;
use trystd::io;
use trystd::io::Out;
use trystd::os;

pub fn run(argc: Word, argv: Word) -> Word {
    let info = os::info();
    let total = info.pages();
    let free = info.free_pages();
    let mut out = Out::to(io::STDOUT);
    out.str("               total        used        free\n");
    write(inout out, "pages:  {:>12}{:>12}{:>12}\n", total, total - free, free);
    write(
        inout out,
        "trytes: {:>12}{:>12}{:>12}\n",
        total * PAGE, (total - free) * PAGE, free * PAGE,
    );
    if out.flush().is_ok() { 0 } else { 1 }
}
