// df: say how full the disk is, on standard output, as Unix's df does:
// its blocks (a page each) used and free, the share used, and its
// inodes (files and directories) and how many are free. There is one
// disk, the file server's, holding /. Exit with 0, with 1 if output
// fails, or with 2 if there is no filesystem (said on standard error).

use trystd::fs;
use trystd::io;
use trystd::io::Out;

pub fn run(argc: Word, argv: Word) -> Word {
    match fs::space() {
        Ok(s) => {
            let used = s.blocks - s.blocks_free;
            // The share used, rounded up as Unix's df does.
            let share = if s.blocks > 0 { (used * 100 + s.blocks - 1) / s.blocks } else { 0 };
            let mut out = Out::to(io::STDOUT);
            out.str("Filesystem    Blocks     Used     Free  Use%   Inodes    IFree  Mounted on\n");
            write(
                inout out,
                "disk0      {:>9}{:>9}{:>9}{:>5}%{:>9}{:>9}  /\n",
                s.blocks, used, s.blocks_free, share, s.inodes, s.inodes_free,
            );
            if out.flush().is_ok() { 0 } else { 1 }
        }
        Err(_) => {
            io::eprint("df: no filesystem");
            2
        }
    }
}
