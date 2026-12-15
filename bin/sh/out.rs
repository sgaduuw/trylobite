//! Output without core::fmt or the heap: bytes and numbers gathered in a
//! small buffer and written to a descriptor by number, so that what the
//! shell prints goes wherever descriptor 1 or 2 points at the time.

use core::mem::ManuallyDrop;

use trystd::fs::{File, OwnedFd};
use trystd::sys;
use trynum::Word;
use trystd::prelude::*;

/// Descriptor `fd` as a File that is never closed by dropping it.
pub fn fd_file(fd: Word) -> ManuallyDrop<File> {
    ManuallyDrop::new(File::from_fd(OwnedFd::from_raw_w(fd)))
}

const OUT_MAX: usize = 120;

pub struct Out {
    fd: Word,
    buf: [u8; OUT_MAX],
    len: usize,
}

impl Out {
    pub const fn new(fd: Word) -> Out {
        Out { fd, buf: [0; OUT_MAX], len: 0 }
    }

    /// Standard error, for what the shell says about a command.
    pub const fn err() -> Out {
        Out::new(sys::word::STDERR)
    }

    pub fn b(&mut self, s: &[u8]) -> &mut Out {
        for &c in s {
            self.c(c);
        }
        self
    }

    pub fn c(&mut self, c: u8) -> &mut Out {
        if self.len == OUT_MAX {
            self.flush();
        }
        self.buf[self.len] = c;
        self.len += 1;
        self
    }

    /// `n` copies of `c`.
    pub fn rep(&mut self, n: usize, c: u8) -> &mut Out {
        for _ in 0..n {
            self.c(c);
        }
        self
    }

    /// `n` in decimal.
    pub fn n(&mut self, n: Word) -> &mut Out {
        self.b(&crate::expand::number(n))
    }

    /// The number of the system error `e` names, 0 for none.
    pub fn code(&mut self, e: &io::Error) -> &mut Out {
        self.n(Word::new(e.raw_os_error().unwrap_or(0).into()))
    }

    /// A newline, and out it goes.
    pub fn nl(&mut self) {
        self.c(b'\n');
        self.flush();
    }

    pub fn flush(&mut self) {
        if self.len > 0 {
            // Nobody to tell when the console is gone or a pipe's reader left.
            let _ = fd_file(self.fd).write_all(&self.buf[..self.len]);
            self.len = 0;
        }
    }
}
