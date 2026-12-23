// dmesg: say the kernel's log on standard output: what it printed
// since boot, as far back as it keeps (LOG_SIZE code points), as Unix's
// dmesg prints the kernel's message buffer. The boot report is there,
// init's lines, and every process's ending. Exit with 0, or with 1 if
// output fails.

use trystd::io;
use trystd::os;

fn copy() -> Result[(), Word] {
    let mut buf: [Tryte; io::CHUNK] = [0; io::CHUNK];
    let mut start = 0;
    loop {
        let (n, next) = os::read_log(inout buf[..], start)?;
        if n == 0 {
            return Ok(());
        }
        io::write_all(io::STDOUT, buf[..n])?;
        start = next;
    }
}

pub fn run(argc: Word, argv: Word) -> Word {
    if copy().is_ok() { 0 } else { 1 }
}
