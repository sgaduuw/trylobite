// Reading and writing descriptors, and output put together before it is
// written.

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

// Read into `buf`, which is not empty, from descriptor `fd`: how many
// trytes, 0 at the end.
pub fn read(fd: Word, inout buf: [Tryte]) -> Result[Word, Word] {
    let most = buf.len();
    // SAFETY: the kernel writes at most that many trytes from buf's first,
    // and buf is this call's alone.
    let n = unsafe { tst_sys(SYS_READ, fd, builtin::addr_mut(buf[0]) as Word, most, 0, 0) };
    if n < 0 { Err(n) } else { Ok(n) }
}

// Add all that `fd` has left to `v`: how many trytes.
pub fn read_to_end(fd: Word, inout v: Vec[Tryte]) -> Result[Word, Word] {
    let had = v.len();
    let mut buf: [Tryte; 3 * CHUNK] = [0; 3 * CHUNK];
    loop {
        let n = read(fd, inout buf[..])?;
        if n == 0 {
            return Ok(v.len() - had);
        }
        v.append(buf[..n]);
    }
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
// `flush`; what is still there when it goes out of scope is not. The
// first error is kept, and nothing is written after it. A Writer, so
// `write(inout o, "{}", ..)` works, but `str` and `put` cost less where
// there is no number to write.
pub struct Out { fd: Word, n: Word, done: Result[(), Word], buf: [Tryte; CHUNK] }

impl Out {
    pub fn to(fd: Word) -> Out {
        Out { fd: fd, n: 0, done: Ok(()), buf: [0; CHUNK] }
    }

    pub fn put(inout self, t: Tryte) {
        if self.n == CHUNK {
            self.empty();
        }
        self.buf[self.n] = t;
        self.n += 1;
    }

    pub fn str(inout self, s: [Tryte]) {
        for t in s {
            self.put(t);
        }
    }

    // Write what is there: Err with the first error there was.
    pub fn flush(inout self) -> Result[(), Word] {
        self.empty();
        self.done
    }

    // End the line and flush.
    pub fn line(inout self) -> Result[(), Word] {
        self.put(NEWLINE);
        self.flush()
    }

    fn empty(inout self) {
        if self.done.is_ok() {
            self.done = write_all(self.fd, self.buf[0..self.n]);
        }
        self.n = 0;
    }
}

impl Writer for Out {
    fn write(inout self, s: [Tryte]) {
        self.str(s);
    }
}

// Say `s`, a line on standard error. With that gone there is nowhere left
// to complain, so its own error is dropped.
pub fn eprint(s: [Tryte]) {
    let mut o = Out::to(STDERR);
    o.str(s);
    let _ = o.line();
}
