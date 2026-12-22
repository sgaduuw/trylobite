// Reading and writing descriptors, and output put together before it is
// written. `Show` and `format` replace Out when Tryst has them, so it
// does no more than the programs here need.

use env::length;
use env::tryte;
use layout::E_IO;
use layout::SYS_READ;
use layout::SYS_WRITE;
use sys::tst_sys;

// The descriptors every program starts with.
pub const STDIN: Word = 0;
pub const STDOUT: Word = 1;
pub const STDERR: Word = 2;

// Trytes a read or a write moves at a time.
pub const CHUNK: Word = 243;

const NEWLINE: Tryte = 10;

// Read into `buf` from descriptor `fd`: how many trytes, 0 at the end.
pub fn read(fd: Word, inout buf: [Tryte; CHUNK]) -> Result[Word, Word] {
    // SAFETY: the kernel writes at most CHUNK trytes from buf's first, and
    // buf is this call's alone.
    let n = unsafe { tst_sys(SYS_READ, fd, builtin::addr_mut(buf[0]) as Word, CHUNK, 0, 0) };
    if n < 0 { Err(n) } else { Ok(n) }
}

// Write all of `s` to descriptor `fd`, in as many writes as it takes. A
// server that takes nothing would have it try for ever, so that is E_IO.
pub fn write_all(fd: Word, s: [Tryte]) -> Result[(), Word] {
    let mut at = 0;
    while at < s.len() {
        // SAFETY: at is below the length, so the kernel reads the trytes of
        // s from at to its end, which the borrow keeps in place.
        let n = unsafe { tst_sys(SYS_WRITE, fd, builtin::addr(s[at]) as Word, s.len() - at, 0, 0) };
        if n <= 0 {
            return Err(if n < 0 { n } else { E_IO });
        }
        at += n;
    }
    Ok(())
}

// Output for one descriptor, written when CHUNK trytes are there and at
// `line`. The first error is kept, and nothing is written after
// it. Unlike the Rust's Line, which drops what runs past its buffer, a
// long line is written whole.
pub struct Out { fd: Word, n: Word, done: Result[(), Word], buf: [Tryte; CHUNK] }

pub fn out(fd: Word) -> Out {
    Out { fd: fd, n: 0, done: Ok(()), buf: [0; CHUNK] }
}

impl Out {
    pub fn put(inout self, t: Tryte) {
        if self.n == CHUNK {
            self.write();
        }
        self.buf[self.n] = t;
        self.n += 1;
    }

    pub fn str(inout self, s: [Tryte]) {
        for t in s {
            self.put(t);
        }
    }

    // The string at `s`, ended by a 0: an argument or one of the
    // environment's (env).
    pub fn arg(inout self, s: Word) {
        for i in 0..length(s) {
            self.put(tryte(s, i));
        }
    }

    // `n`, which is not negative, in decimal.
    pub fn num(inout self, n: Word) {
        if n >= 10 {
            self.num(n / 10);
        }
        self.put(('0' as Word + n % 10) as Tryte);
    }

    // End the line and write what is there: Err with the first error there
    // was.
    pub fn line(inout self) -> Result[(), Word] {
        self.put(NEWLINE);
        self.write();
        self.done
    }

    fn write(inout self) {
        if self.done.is_ok() {
            self.done = write_all(self.fd, self.buf[0..self.n]);
        }
        self.n = 0;
    }
}

// Say `s`, a line on standard error. With that gone there is nowhere left
// to complain, so its own error is dropped.
pub fn eprint(s: [Tryte]) {
    let mut o = out(STDERR);
    o.str(s);
    let _ = o.line();
}
