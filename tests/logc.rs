//! logc OP...: a client of /dev/log for tests/test_logd.py, which does
//! each OP in order and says on standard output what each call gave:
//!
//!   open            open /dev/log; later ops use this handle
//!   name:NAME       IO_LOGNAME
//!   set:S,K,A,C     IO_LOGSET with these four words
//!   say:TEXT        write TEXT and a newline; part:TEXT without one,
//!                   where \r and \n stand for those bytes
//!   thread:TEXT     part, from a second thread
//!   many:N          N writes, `line 1` to `line N`; says how many failed
//!   burst:N         N lines of 80 bytes in one write
//!   long:N          a line of N bytes
//!   eat             take all the memory the machine has left
//!   soak            leave unfinished lines on many handles, long ones first,
//!                   until logd has only what it keeps to spare
//!   logs:N          open, name and write N logs (up to 676), each with a
//!                   long name; says how many could not be
//!   bad             a write from no memory of this process
//!   read            a read
//!   close           close the handle
//!   hold:PATH       open PATH to read, and keep it open
//!   held            what is left to read of it, in bytes
//!   sleep:MS        wait
#![no_std]

use trynum::Word;
use trystd::fs::File;
use trystd::prelude::*;
use trystd::sys::{self, Words, index, word};
use trystd::time::Duration;

trystd::main!(run);

const LETTERS: &[u8; 26] = b"abcdefghijklmnopqrstuvwxyz";

fn number(s: &str) -> Word {
    let (minus, digits) = s.strip_prefix('-').map_or((false, s), |d| (true, d));
    let n = digits.bytes().fold(Word::ZERO, |n, b| n * Word::new(10) + Word::from(b - b'0'));
    if minus { -n } else { n }
}

fn iocall(fd: Word, op: Word, x: Word, y: Word) -> Word {
    sys::call(word::SYS_IOCALL, &[fd, op, x, y])
}

fn write(fd: Word, bytes: &[u8]) -> Word {
    iocall(fd, word::IO_WRITE, sys::len(bytes.as_ptr() as usize), sys::len(bytes.len()))
}

fn unescaped(text: &str) -> String {
    text.replace("\\r", "\r").replace("\\n", "\n")
}

fn run() -> io::Result<()> {
    let mut fd = -Word::ONE;
    let mut held: Option<File> = None;
    for arg in env::args().skip(1) {
        let (op, rest) = arg.split_once(':').unwrap_or((arg, ""));
        let gave = match op {
            "open" => {
                let path = b"/dev/log\0";
                match sys::FS.call(word::FS_OPEN, &[sys::len(path.as_ptr() as usize), word::O_RDWR, Word::ZERO]) {
                    Ok(new) => {
                        fd = new;
                        Word::ZERO
                    }
                    Err(e) => {
                        sayln!("open: ", &e);
                        continue;
                    }
                }
            }
            "name" => iocall(fd, word::IO_LOGNAME, sys::len(rest.as_ptr() as usize), sys::len(rest.len())),
            "set" => {
                let mut rules: Words<{ index::LOG_RULES + 4 }> = Words::new();
                rest.split(',').enumerate().for_each(|(i, w)| rules.set_word(3 * i, number(w)));
                iocall(fd, word::IO_LOGSET, rules.ptr(), Word::ZERO)
            }
            "say" => write(fd, (String::from(rest) + "\n").as_bytes()),
            "part" => write(fd, unescaped(rest).as_bytes()),
            "thread" => {
                let text = unescaped(rest);
                thread::Builder::new().spawn(move || write(fd, text.as_bytes()))?.join()?
            }
            "many" => {
                let mut failed = Word::ZERO;
                let mut i = Word::ONE;
                while i <= number(rest) {
                    let mut line = Line::new();
                    say!(line; "line ", i, "\n");
                    if write(fd, line.as_bytes()) != sys::len(line.as_bytes().len()) {
                        failed += Word::ONE;
                    }
                    i += Word::ONE;
                }
                failed
            }
            "burst" => write(fd, ("b".repeat(79) + "\n").repeat(number(rest).to_usize().unwrap_or(0)).as_bytes()),
            "long" => write(fd, ("x".repeat(number(rest).to_usize().unwrap_or(0)) + "\n").as_bytes()),
            "eat" => {
                for size in [index::PAGE, 2187, 243] {
                    let mut v: Vec<u8> = Vec::new();
                    while v.try_reserve_exact(size).is_ok() {
                        core::mem::forget(core::mem::take(&mut v));
                    }
                }
                Word::ZERO
            }
            "soak" => {
                let mut failed = Word::ZERO;
                let path = b"/dev/log\0";
                let sizes =
                    [(4000, 6), (2000, 5), (1000, 5), (500, 8), (250, 8), (120, 8), (60, 8), (30, 10), (8, 8)];
                for (size, times) in sizes {
                    for _ in 0..times {
                        let args = [sys::len(path.as_ptr() as usize), word::O_RDWR, Word::ZERO];
                        let new = sys::FS.call(word::FS_OPEN, &args)?;
                        let named = iocall(new, word::IO_LOGNAME, sys::len(b"soak".as_ptr() as usize), Word::new(4));
                        if named != Word::ZERO || write(new, &[b'p'; 4000][..size]) != sys::len(size) {
                            failed += Word::ONE;
                        }
                    }
                }
                failed
            }
            "logs" => {
                let mut failed = Word::ZERO;
                for i in 0..number(rest).to_usize().unwrap_or(0) {
                    let path = b"/dev/log\0";
                    let args = [sys::len(path.as_ptr() as usize), word::O_RDWR, Word::ZERO];
                    let mut name = [b'a'; index::LOG_NAME_MAX];
                    name[..2].copy_from_slice(&[LETTERS[i / 26], LETTERS[i % 26]]);
                    let Ok(new) = sys::FS.call(word::FS_OPEN, &args) else {
                        failed += Word::ONE;
                        continue;
                    };
                    let named = iocall(new, word::IO_LOGNAME, sys::len(name.as_ptr() as usize), sys::len(name.len()));
                    if named != Word::ZERO || write(new, b"hello\n") != Word::new(6) {
                        failed += Word::ONE;
                    }
                    fs::close(new);
                }
                failed
            }
            "bad" => iocall(fd, word::IO_WRITE, Word::ZERO, Word::new(10)),
            "read" => {
                let mut buf = [0u8; 8];
                iocall(fd, word::IO_READ, sys::len(buf.as_mut_ptr() as usize), Word::new(8))
            }
            "close" => {
                fs::close(fd);
                Word::ZERO
            }
            "hold" => {
                held = Some(File::open(rest)?);
                Word::ZERO
            }
            "held" => {
                let mut all = Vec::new();
                sys::len(held.as_mut().map_or(Ok(0), |f| f.read_to_end(&mut all))?)
            }
            _ => {
                thread::sleep(Duration::from_millis(number(rest)));
                continue;
            }
        };
        sayln!(op, " ", gave);
    }
    Ok(())
}
