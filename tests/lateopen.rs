//! lateopen: queue lines, send logd (process 4) SIGTERM, then open a log
//! again and again, and write to the first descriptor too: how many of each
//! were taken (tests/test_logd.py).
#![no_std]

use trynum::Word;
use trystd::prelude::*;
use trystd::signal;
use trystd::sys::{self, word};

trystd::main!(run);

fn iocall(fd: Word, op: Word, b: &[u8]) -> Word {
    sys::call(word::SYS_IOCALL, &[fd, op, sys::len(b.as_ptr() as usize), sys::len(b.len())])
}

fn open(name: &str) -> io::Result<Word> {
    let path = b"/dev/log\0";
    let fd = sys::FS.call(word::FS_OPEN, &[sys::len(path.as_ptr() as usize), word::O_RDWR, Word::ZERO])?;
    iocall(fd, word::IO_LOGNAME, name.as_bytes());
    Ok(fd)
}

fn run() -> io::Result<()> {
    let old = open("old")?;
    iocall(old, word::IO_WRITE, ("b".repeat(79) + "\n").repeat(60).as_bytes());
    signal::kill(Word::new(4), word::SIGTERM)?;
    let (mut took, mut stray) = (Word::ZERO, Word::ZERO);
    for _ in 0..200 {
        let Ok(fd) = open("late") else { break };
        if iocall(fd, word::IO_WRITE, b"late\n") == Word::new(5) {
            took += Word::ONE;
        }
        if iocall(old, word::IO_WRITE, b"stray\n") == Word::new(6) {
            stray += Word::ONE;
        }
    }
    sayln!("took ", took, " stray ", stray);
    Ok(())
}
