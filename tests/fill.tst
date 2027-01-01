// fill PATH: make PATH and write a page at a time until a write fails,
// then say on standard output how many whole blocks went in, and on
// standard error why it stopped (`fill: PATH: why`). Exit with 1: the
// write that failed is the point of it, and a PATH that cannot be made
// fails the same way, with no count.

use layout::MODE_FILE;
use layout::PAGE;
use trystd::env;
use trystd::error;
use trystd::fs;
use trystd::io;

// Static, not on the stack, which has no room for a page.
static ZEROS: [Tryte; PAGE] = [0; PAGE];

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let path = args.at(1);
    let file = match fs::create_as(path, MODE_FILE) {
        Ok(file) => file,
        Err(e) => {
            error::complain("fill", path, e);
            return 1;
        }
    };
    let mut written = 0;
    loop {
        match io::write_some(file.fd(), ZEROS[..]) {
            Ok(n) => { written += n; }
            Err(e) => {
                error::complain("fill", path, e);
                println("{}", written / PAGE);
                return 1;
            }
        }
    }
}
