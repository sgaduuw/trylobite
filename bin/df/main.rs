//! df: say how full the disk is, on standard output, as Unix's df does:
//! its blocks (a page each) used and free, the share used, and its
//! inodes (files and directories) and how many are free. There is one
//! disk, the file server's, holding /. Exit with 0, with 1 if output
//! fails, or with 2 if there is no filesystem (said on standard error).
#![no_std]

use trynum::Word;
use trystd::io::form::Right;
use trystd::prelude::*;

trystd::main!(run);

fn run() -> Word {
    let Ok(s) = fs::statfs() else {
        Line::new().str("df: no filesystem").eprint();
        return Word::new(2);
    };
    let (blocks, free) = (s.blocks_w(), s.blocks_free_w());
    let used = blocks - free;
    // The share used, rounded up as Unix's df does.
    let share = if blocks > Word::ZERO { (used * Word::new(100) + blocks - Word::ONE) / blocks } else { Word::ZERO };
    let mut line = Line::new();
    line.str("Filesystem    Blocks     Used     Free  Use%   Inodes    IFree  Mounted on");
    let said = line.print().and_then(|()| {
        line.str("disk0      ").emit(Right(blocks, 9)).emit(Right(used, 9));
        line.emit(Right(free, 9)).emit(Right(share, 5)).byte(b'%');
        line.emit(Right(s.inodes_w(), 9)).emit(Right(s.inodes_free_w(), 9)).str("  /");
        line.print()
    });
    Word::from(u8::from(said.is_err()))
}
