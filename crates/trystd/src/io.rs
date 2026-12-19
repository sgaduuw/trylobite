//! Reading and writing, as std::io has them: the `Read`, `Write`,
//! `BufRead` and `Seek` traits, an `Error` that carries the kernel's
//! error, and standard input, output and error.
//!
//! Standard output is line buffered: what is printed goes out at each
//! newline, when the buffer fills, before a child starts, and when the
//! program ends through `main!` or `process::exit`. Standard error is
//! not buffered.

use alloc::string::String;
use alloc::vec::Vec;
#[cfg(test)]
use core::fmt;

use trynum::{B32, DWord, Float, Trit, Tryte, Word};

use crate::sync::LibLock;
use crate::sys;

pub mod form;

use form::{Millis, Octet};

/// What went wrong: the kernel's error (a negative E_ number), or one
/// the library found itself.
#[derive(Clone, Copy, PartialEq, Eq)]
pub struct Error {
    repr: Repr,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Repr {
    Os(i32),
    Simple(ErrorKind, &'static str),
}

/// The kind of an error, to match on, as std's.
#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
#[non_exhaustive]
pub enum ErrorKind {
    NotFound,
    PermissionDenied,
    AlreadyExists,
    NotADirectory,
    IsADirectory,
    DirectoryNotEmpty,
    InvalidInput,
    InvalidData,
    InvalidFilename,
    TimedOut,
    WriteZero,
    StorageFull,
    FileTooLarge,
    ResourceBusy,
    BrokenPipe,
    Interrupted,
    ConnectionRefused,
    ConnectionReset,
    HostUnreachable,
    UnexpectedEof,
    OutOfMemory,
    Unsupported,
    Other,
}

pub type Result<T> = core::result::Result<T, Error>;

impl Error {
    /// The error for the kernel's (negative) error number `code`. The
    /// kernel's numbers are all small; one past an i32 cannot be one of
    /// them, so it is E_INVAL's.
    pub fn from_raw(code: Word) -> Error {
        Error {
            repr: Repr::Os(code.to_i32().unwrap_or(sys::E_INVAL)),
        }
    }

    /// An error the library or a program finds itself.
    pub const fn new(kind: ErrorKind, message: &'static str) -> Error {
        Error {
            repr: Repr::Simple(kind, message),
        }
    }

    /// The kernel's error number, if it came from the kernel.
    pub fn raw_os_error(&self) -> Option<i32> {
        match self.repr {
            Repr::Os(code) => Some(code),
            Repr::Simple(..) => None,
        }
    }

    pub fn kind(&self) -> ErrorKind {
        let code = match self.repr {
            Repr::Os(code) => code,
            Repr::Simple(kind, _) => return kind,
        };
        use ErrorKind::*;
        match code {
            sys::E_NOENT => NotFound,
            sys::E_NOTDIR => NotADirectory,
            sys::E_ISDIR => IsADirectory,
            sys::E_NOTEMPTY => DirectoryNotEmpty,
            sys::E_INVAL | sys::E_FAULT | sys::E_BADF => InvalidInput,
            sys::E_NAMETOOLONG => InvalidFilename,
            sys::E_EXIST => AlreadyExists,
            sys::E_NOSPC => StorageFull,
            sys::E_FBIG => FileTooLarge,
            sys::E_BUSY => ResourceBusy,
            sys::E_PERM | sys::E_ACCES => PermissionDenied,
            sys::E_PIPE => BrokenPipe,
            sys::E_TIMEDOUT => TimedOut,
            sys::E_NOROUTE => HostUnreachable,
            sys::E_REFUSED => ConnectionRefused,
            sys::E_RESET => ConnectionReset,
            sys::E_NOMEM => OutOfMemory,
            sys::E_NOEXEC => InvalidData,
            sys::E_INTR => Interrupted,
            _ => Other,
        }
    }

    /// What went wrong, in words, without core::fmt; a code no one
    /// returns is plain "system error", without its number.
    pub fn description(&self) -> &'static str {
        self.message()
    }

    fn message(&self) -> &'static str {
        let code = match self.repr {
            Repr::Os(code) => code,
            Repr::Simple(_, message) => return message,
        };
        match code {
            sys::E_NOENT => "no such file or directory",
            sys::E_NOTDIR => "not a directory",
            sys::E_ISDIR => "is a directory",
            sys::E_BADF => "bad descriptor",
            sys::E_MFILE => "too many open files",
            sys::E_INVAL => "invalid argument",
            sys::E_NAMETOOLONG => "name too long",
            sys::E_FAULT => "bad address",
            sys::E_NOEXEC => "not a program",
            sys::E_IO => "input/output error",
            sys::E_EXIST => "already exists",
            sys::E_NOSPC => "no space left",
            sys::E_NOTEMPTY => "directory not empty",
            sys::E_FBIG => "file too large",
            sys::E_BUSY => "busy",
            sys::E_NOROOM => "buffer too small",
            sys::E_PERM => "not allowed",
            sys::E_ACCES => "permission denied",
            sys::E_PIPE => "broken pipe",
            sys::E_INTR => "interrupted",
            sys::E_2BIG => "environment too large",
            sys::E_TIMEDOUT => "timed out",
            sys::E_NOROUTE => "no route to host",
            sys::E_REFUSED => "connection refused",
            sys::E_RESET => "connection reset",
            sys::E_NOFS => "no filesystem",
            sys::E_NOMEM => "out of memory",
            sys::E_NOPROC => "no such process or program",
            sys::E_NOSLOT => "no free process slot",
            // Every error code is -1 to -30, and this is the one without a
            // name: said by its number, from a fixed
            // string rather than a decimal printer, which would cost every
            // program that writes an error some 450 trytes (the owner's
            // decision D, #223).
            sys::E_AGAIN => "system error -27",
            _ => "system error",
        }
    }
}

impl From<ErrorKind> for Error {
    fn from(kind: ErrorKind) -> Error {
        Error::new(kind, "error")
    }
}

#[cfg(test)]
impl fmt::Debug for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self.repr {
            Repr::Os(code) => write!(
                f,
                "Os {{ code: {code}, kind: {:?}, message: {:?} }}",
                self.kind(),
                self.message()
            ),
            Repr::Simple(kind, message) => write!(f, "{kind:?}: {message}"),
        }
    }
}

const INVALID_UTF8: Error =
    Error::new(ErrorKind::InvalidData, "stream did not contain valid UTF-8");
const UNEXPECTED_EOF: Error = Error::new(ErrorKind::UnexpectedEof, "failed to fill whole buffer");
const WRITE_ZERO: Error = Error::new(ErrorKind::WriteZero, "failed to write whole buffer");

/// A source of bytes.
pub trait Read {
    /// Read into `buf`: how many bytes, 0 at the end.
    fn read(&mut self, buf: &mut [u8]) -> Result<usize>;

    /// Read to the end, appending to `buf`: how many bytes.
    fn read_to_end(&mut self, buf: &mut Vec<u8>) -> Result<usize> {
        let start = buf.len();
        let mut chunk = [0u8; CHUNK];
        loop {
            match self.read(&mut chunk)? {
                0 => return Ok(buf.len() - start),
                n => buf.extend_from_slice(&chunk[..n]),
            }
        }
    }

    /// Read to the end, appending to `s`; InvalidData, with `s` as it
    /// was, if what came is not UTF-8.
    fn read_to_string(&mut self, s: &mut String) -> Result<usize> {
        let mut bytes = Vec::new();
        let n = self.read_to_end(&mut bytes)?;
        s.push_str(core::str::from_utf8(&bytes).map_err(|_| INVALID_UTF8)?);
        Ok(n)
    }

    /// Fill `buf` exactly: UnexpectedEof if the end comes first.
    fn read_exact(&mut self, mut buf: &mut [u8]) -> Result<()> {
        while !buf.is_empty() {
            match self.read(buf)? {
                0 => return Err(UNEXPECTED_EOF),
                n => buf = &mut buf[n..],
            }
        }
        Ok(())
    }

    /// An iterator over the bytes, each a `Result`.
    fn bytes(self) -> Bytes<Self>
    where
        Self: Sized,
    {
        Bytes { inner: self }
    }
}

/// How much `read_to_end`, `BufReader` and standard input and output
/// move at a time.
const CHUNK: usize = 256;

/// How much `copy` moves at a time: 6,561 (3⁸), a third of a 19,683-tryte
/// block. A file write stops at the end of its block and copies and sums
/// that whole block if it is committed, so the write calls per block are
/// the cost: 256 took 77, this takes 3, and a divisor of the block keeps
/// every call inside one. The buffer is on the caller's stack: a main
/// stack grows as it is reached, but a thread's is a fixed heap block
/// (`thread::DEFAULT_STACK`, 16,384), which a whole block would overrun.
const COPY_CHUNK: usize = 6_561;

/// A sink for bytes.
pub trait Write {
    /// Write some of `buf`: how many bytes were taken.
    fn write(&mut self, buf: &[u8]) -> Result<usize>;

    /// Send on whatever is buffered.
    fn flush(&mut self) -> Result<()> {
        Ok(())
    }

    /// Write all of `buf`, as many writes as it takes.
    fn write_all(&mut self, mut buf: &[u8]) -> Result<()> {
        while !buf.is_empty() {
            match self.write(buf)? {
                0 => return Err(WRITE_ZERO),
                n => buf = &buf[n..],
            }
        }
        Ok(())
    }
}

/// Where to seek from, as std's.
#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
pub enum SeekFrom {
    Start(u64),
    End(i64),
    Current(i64),
}

pub trait Seek {
    /// Move to a position: the new one, from the start.
    fn seek(&mut self, pos: SeekFrom) -> Result<u64>;

    fn rewind(&mut self) -> Result<()> {
        self.seek(SeekFrom::Start(0)).map(|_| ())
    }

    fn stream_position(&mut self) -> Result<u64> {
        self.seek(SeekFrom::Current(0))
    }
}

/// A reader with a buffer, read a line at a time.
pub trait BufRead: Read {
    /// What is buffered, reading more if nothing is: empty at the end.
    fn fill_buf(&mut self) -> Result<&[u8]>;

    /// Mark `n` bytes of the buffer used.
    fn consume(&mut self, n: usize);

    /// Read up to and including `byte`, or to the end, appending to
    /// `buf`: how many bytes, 0 at the end.
    fn read_until(&mut self, byte: u8, buf: &mut Vec<u8>) -> Result<usize> {
        let mut read = 0;
        loop {
            let (done, used) = {
                let available = self.fill_buf()?;
                match available.iter().position(|&b| b == byte) {
                    Some(i) => {
                        buf.extend_from_slice(&available[..=i]);
                        (true, i + 1)
                    }
                    None => {
                        buf.extend_from_slice(available);
                        (available.is_empty(), available.len())
                    }
                }
            };
            self.consume(used);
            read += used;
            if done {
                return Ok(read);
            }
        }
    }

    /// Read a line, its newline included, appending to `s`: how many
    /// bytes, 0 at the end.
    fn read_line(&mut self, s: &mut String) -> Result<usize> {
        let mut bytes = Vec::new();
        let n = self.read_until(b'\n', &mut bytes)?;
        s.push_str(core::str::from_utf8(&bytes).map_err(|_| INVALID_UTF8)?);
        Ok(n)
    }

    /// The lines, each without its newline (or "\r\n").
    fn lines(self) -> Lines<Self>
    where
        Self: Sized,
    {
        Lines { inner: self }
    }

    /// The pieces between each `byte`, without it.
    fn split(self, byte: u8) -> Split<Self>
    where
        Self: Sized,
    {
        Split { inner: self, byte }
    }
}

pub struct Lines<B> {
    inner: B,
}

impl<B: BufRead> Iterator for Lines<B> {
    type Item = Result<String>;

    fn next(&mut self) -> Option<Result<String>> {
        let mut line = String::new();
        match self.inner.read_line(&mut line) {
            Ok(0) => None,
            Ok(_) => {
                if line.ends_with('\n') {
                    line.pop();
                    if line.ends_with('\r') {
                        line.pop();
                    }
                }
                Some(Ok(line))
            }
            Err(e) => Some(Err(e)),
        }
    }
}

pub struct Split<B> {
    inner: B,
    byte: u8,
}

impl<B: BufRead> Iterator for Split<B> {
    type Item = Result<Vec<u8>>;

    fn next(&mut self) -> Option<Result<Vec<u8>>> {
        let mut piece = Vec::new();
        match self.inner.read_until(self.byte, &mut piece) {
            Ok(0) => None,
            Ok(_) => {
                if piece.last() == Some(&self.byte) {
                    piece.pop();
                }
                Some(Ok(piece))
            }
            Err(e) => Some(Err(e)),
        }
    }
}

pub struct Bytes<R> {
    inner: R,
}

impl<R: Read> Iterator for Bytes<R> {
    type Item = Result<u8>;

    fn next(&mut self) -> Option<Result<u8>> {
        let mut b = [0u8];
        match self.inner.read(&mut b) {
            Ok(0) => None,
            Ok(_) => Some(Ok(b[0])),
            Err(e) => Some(Err(e)),
        }
    }
}

/// A reader with a buffer in front, for `BufRead`.
pub struct BufReader<R> {
    inner: R,
    buf: [u8; CHUNK],
    pos: usize,
    len: usize,
}

impl<R: Read> BufReader<R> {
    pub fn new(inner: R) -> BufReader<R> {
        BufReader {
            inner,
            buf: [0; CHUNK],
            pos: 0,
            len: 0,
        }
    }

    pub fn get_ref(&self) -> &R {
        &self.inner
    }

    pub fn into_inner(self) -> R {
        self.inner
    }
}

impl<R: Read> Read for BufReader<R> {
    fn read(&mut self, out: &mut [u8]) -> Result<usize> {
        if self.pos == self.len && out.len() >= CHUNK {
            return self.inner.read(out);
        }
        let available = self.fill_buf()?;
        let n = available.len().min(out.len());
        out[..n].copy_from_slice(&available[..n]);
        self.consume(n);
        Ok(n)
    }
}

impl<R: Read> BufRead for BufReader<R> {
    fn fill_buf(&mut self) -> Result<&[u8]> {
        if self.pos == self.len {
            self.len = self.inner.read(&mut self.buf)?;
            self.pos = 0;
        }
        Ok(&self.buf[self.pos..self.len])
    }

    fn consume(&mut self, n: usize) {
        self.pos = (self.pos + n).min(self.len);
    }
}

impl Read for &[u8] {
    fn read(&mut self, buf: &mut [u8]) -> Result<usize> {
        let n = self.len().min(buf.len());
        buf[..n].copy_from_slice(&self[..n]);
        *self = &self[n..];
        Ok(n)
    }
}

impl BufRead for &[u8] {
    fn fill_buf(&mut self) -> Result<&[u8]> {
        Ok(self)
    }

    fn consume(&mut self, n: usize) {
        *self = &self[n.min(self.len())..];
    }
}

impl Write for Vec<u8> {
    fn write(&mut self, buf: &[u8]) -> Result<usize> {
        self.extend_from_slice(buf);
        Ok(buf.len())
    }
}

impl<R: Read + ?Sized> Read for &mut R {
    fn read(&mut self, buf: &mut [u8]) -> Result<usize> {
        (**self).read(buf)
    }
}

impl<W: Write + ?Sized> Write for &mut W {
    fn write(&mut self, buf: &[u8]) -> Result<usize> {
        (**self).write(buf)
    }

    fn flush(&mut self) -> Result<()> {
        (**self).flush()
    }
}

/// Copy everything from `reader` to `writer`: how many bytes.
pub fn copy<R: Read + ?Sized, W: Write + ?Sized>(reader: &mut R, writer: &mut W) -> Result<u64> {
    let mut chunk = [0u8; COPY_CHUNK];
    let mut total = 0u64;
    loop {
        match reader.read(&mut chunk)? {
            0 => return Ok(total),
            n => {
                writer.write_all(&chunk[..n])?;
                total += n as u64;
            }
        }
    }
}

// --- the descriptors underneath -------------------------------------------------

// Reads and writes take trysys's register entries, not its six words at
// tp: a descriptor, an address under USER_TOP and a length are 32-bit
// values by the machine's layout, so none is cut, and the benchmark's
// pipes would pay for every word stored and loaded (#223, PR 8b).

/// Read from descriptor `fd` into `buf`.
pub(crate) fn read_fd(fd: i32, buf: &mut [u8]) -> Result<usize> {
    // SAFETY: trysys's entry passes the three registers to the kernel,
    // which writes at most `buf.len()` bytes of `buf`, ours to write.
    let n = unsafe { trysys::read(fd, buf.as_mut_ptr(), buf.len()) };
    usize::try_from(n).map_err(|_| Error::from_raw(-sys::len(n.unsigned_abs())))
}

/// Write to descriptor `fd` from `buf`.
pub(crate) fn write_fd(fd: i32, buf: &[u8]) -> Result<usize> {
    // SAFETY: as `read_fd`'s; the kernel only reads `buf`.
    let n = unsafe { trysys::write(fd, buf.as_ptr(), buf.len()) };
    usize::try_from(n).map_err(|_| Error::from_raw(-sys::len(n.unsigned_abs())))
}

/// The size of the terminal behind standard output, as `(columns, rows)`,
/// as the terminal_size crate gives it; None when standard output is not
/// the console (a file, a pipe) or the machine does not know the size.
/// Ask again before each screen: the console follows the terminal as it
/// is resized.
pub fn terminal_size() -> Option<(usize, usize)> {
    terminal_size_of(1)
}

/// Whether descriptor `fd` is the console, as Unix's isatty: only the
/// console answers IO_WINSIZE.
pub fn is_terminal(fd: i32) -> bool {
    winsize(fd) >= Word::ZERO
}

/// IO_WINSIZE on descriptor `fd`: its answer, the rows and columns in
/// the call's further words.
fn winsize(fd: i32) -> Word {
    sys::call(sys::word::SYS_IOCALL, &[sys::from_i32(fd), sys::word::IO_WINSIZE])
}

/// The same for descriptor `fd` (IO_WINSIZE).
pub fn terminal_size_of(fd: i32) -> Option<(usize, usize)> {
    if winsize(fd) < Word::ZERO {
        return None;
    }
    let (rows, columns) = (sys::more(0).to_usize()?, sys::more(1).to_usize()?);
    (rows > 0 && columns > 0).then_some((columns, rows))
}

// --- standard input, output and error -------------------------------------------

/// The buffers behind standard input and output: one each per program,
/// shared by its threads, each part held by its lock while in use.
struct Std {
    inbuf: [u8; CHUNK],
    inpos: usize,
    inlen: usize,
    outbuf: [u8; CHUNK],
    outlen: usize,
}

static mut STD: Std = Std {
    inbuf: [0; CHUNK],
    inpos: 0,
    inlen: 0,
    outbuf: [0; CHUNK],
    outlen: 0,
};

/// Held while a thread uses inbuf, inpos and inlen.
static IN: LibLock = LibLock::new();
/// Held while a thread uses outbuf and outlen.
static OUT: LibLock = LibLock::new();

fn std() -> &'static mut Std {
    // Each caller holds IN or OUT and touches only that lock's fields.
    // This relies on two things Rust's model does not grant. A thread
    // under IN and one under OUT can each hold this &mut at once, over
    // disjoint fields. And `fill_buf` returns a slice of inbuf after it
    // lets IN go, so Stdin's rule (one reading thread at a time) is what
    // keeps a refill from changing it under its reader.
    // SAFETY: as above: each field has one thread at a time.
    unsafe { &mut *core::ptr::addr_of_mut!(STD) }
}

/// Standard input, buffered: `stdin().lines()`, `read_line`. Its threads
/// share one buffer: read it from one thread at a time.
pub struct Stdin {
    _private: (),
}

pub fn stdin() -> Stdin {
    Stdin { _private: () }
}

impl Stdin {
    /// Read a line, its newline included, appending to `s`.
    pub fn read_line(&self, s: &mut String) -> Result<usize> {
        BufRead::read_line(&mut stdin(), s)
    }

    /// The lines of standard input.
    pub fn lines(self) -> Lines<Stdin> {
        BufRead::lines(self)
    }

    pub fn lock(&self) -> Stdin {
        stdin()
    }
}

impl Read for Stdin {
    fn read(&mut self, out: &mut [u8]) -> Result<usize> {
        IN.lock();
        let s = std();
        let r = if s.inpos == s.inlen {
            read_fd(sys::STDIN, out)
        } else {
            let n = (s.inlen - s.inpos).min(out.len());
            out[..n].copy_from_slice(&s.inbuf[s.inpos..s.inpos + n]);
            s.inpos += n;
            Ok(n)
        };
        IN.unlock();
        r
    }
}

impl BufRead for Stdin {
    fn fill_buf(&mut self) -> Result<&[u8]> {
        IN.lock();
        let s = std();
        if s.inpos == s.inlen {
            match read_fd(sys::STDIN, &mut s.inbuf) {
                Ok(n) => {
                    s.inlen = n;
                    s.inpos = 0;
                }
                Err(e) => {
                    IN.unlock();
                    return Err(e);
                }
            }
        }
        IN.unlock();
        Ok(&s.inbuf[s.inpos..s.inlen])
    }

    fn consume(&mut self, n: usize) {
        IN.lock();
        let s = std();
        s.inpos = (s.inpos + n).min(s.inlen);
        IN.unlock();
    }
}

/// Standard output, line buffered.
pub struct Stdout {
    _private: (),
}

pub fn stdout() -> Stdout {
    Stdout { _private: () }
}

impl Stdout {
    pub fn lock(&self) -> Stdout {
        stdout()
    }
}

impl Write for Stdout {
    fn write(&mut self, buf: &[u8]) -> Result<usize> {
        OUT.lock();
        let r = Held.write(buf);
        OUT.unlock();
        r
    }

    fn flush(&mut self) -> Result<()> {
        OUT.lock();
        let r = Held.flush();
        OUT.unlock();
        r
    }
}

/// Standard output for a thread that holds OUT.
struct Held;

impl Write for Held {
    fn write(&mut self, buf: &[u8]) -> Result<usize> {
        let s = std();
        if s.outlen == 0 && buf.len() >= CHUNK {
            return write_fd(sys::STDOUT, buf);
        }
        let n = (CHUNK - s.outlen).min(buf.len());
        s.outbuf[s.outlen..s.outlen + n].copy_from_slice(&buf[..n]);
        s.outlen += n;
        if s.outlen == CHUNK || buf[..n].contains(&b'\n') {
            self.flush()?;
        }
        Ok(n)
    }

    fn flush(&mut self) -> Result<()> {
        let s = std();
        let mut at = 0;
        while at < s.outlen {
            match write_fd(sys::STDOUT, &s.outbuf[at..s.outlen]) {
                Ok(0) => {
                    s.outlen = 0;
                    return Err(WRITE_ZERO);
                }
                Ok(n) => at += n,
                Err(e) => {
                    s.outlen = 0;
                    return Err(e);
                }
            }
        }
        s.outlen = 0;
        Ok(())
    }
}

/// Standard error, not buffered.
pub struct Stderr {
    _private: (),
}

pub fn stderr() -> Stderr {
    Stderr { _private: () }
}

impl Write for Stderr {
    fn write(&mut self, buf: &[u8]) -> Result<usize> {
        write_fd(sys::STDERR, buf)
    }
}

// --- lines without core::fmt -----------------------------------------------------

/// How long a `Line` may grow: a path and words about it fit.
pub const LINE_MAX: usize = 512;

/// A line of output put together on the stack and written at once,
/// without core::fmt: `Line::new().emit("wc: ").emit(name).emit(why).eprint()`,
/// or with the macros, `esayln!("wc: ", name, why)`.
///
/// What it writes are pieces (`Piece`): text, octets, numbers and the
/// format values of `form`, each writing itself.
///
/// core::fmt is some 6,000 trytes of a program and about 1,000 steps a
/// number. A program that stays under half a page (some 9,800 trytes)
/// runs in its four pages, as an assembly one does, and one past it takes
/// a fifth (docs/kernel.md, memory map), so the small tools of bin/ write
/// with this rather than `println!`. What would run past `LINE_MAX` is
/// dropped; `print` and `eprint` still end the line.
pub struct Line {
    buf: [u8; LINE_MAX],
    len: usize,
}

/// Something a `Line` can write: `line.emit(piece)`. A type writes
/// itself, so the line needs no format strings (#221).
///
/// Text is written as it is, and the numbers (`Word`, `DWord`, `Tryte`,
/// `Trit`, `B32`, `Float`, and `usize` for lengths and counts) in decimal; `form` has the
/// other ways to write them. A `u8` is not a piece, so a byte is never
/// written by accident as a number or as a character: write
/// `form::Octet(b)` for the raw byte (`Octet(b'\n')` is a newline), or
/// widen it to a `usize` or a `Word` for its number. A bare integer
/// literal is a `usize`, the only integer piece: `emit(5)` writes `5`.
/// An `io::Error` writes what it says went wrong, as `Line::error` does.
pub trait Piece {
    fn emit_to(&self, line: &mut Line);
}

impl Piece for &str {
    #[inline]
    fn emit_to(&self, line: &mut Line) {
        line.bytes(self.as_bytes());
    }
}

impl Piece for &[u8] {
    #[inline]
    fn emit_to(&self, line: &mut Line) {
        line.bytes(self);
    }
}

/// A byte string literal, `b"ok"`, as it is written.
impl<const N: usize> Piece for &[u8; N] {
    #[inline]
    fn emit_to(&self, line: &mut Line) {
        line.bytes(&self[..]);
    }
}

/// A length or a count, in decimal. It is the only integer piece, so a
/// bare integer literal, `emit(5)`, infers `usize` and writes `5`.
impl Piece for usize {
    #[inline]
    fn emit_to(&self, line: &mut Line) {
        // Every usize fits a word on detrytus, where it is 32 bits. A
        // host's is wider: there, one past a word would print 0, so a host
        // test asserts it never happens rather than pass on that 0.
        let w = Word::from_usize(*self);
        debug_assert!(w.is_some(), "usize past a word");
        w.unwrap_or(Word::ZERO).emit_to(line)
    }
}

impl Piece for &Error {
    #[inline]
    fn emit_to(&self, line: &mut Line) {
        line.bytes(self.description().as_bytes());
    }
}

impl Piece for Word {
    #[inline]
    fn emit_to(&self, line: &mut Line) {
        self.write_decimal(&mut |digits: &[u8]| {
            line.bytes(digits);
        });
    }
}

/// A float as Rust's `{}` writes an `f64`: the shortest decimal that
/// reads back as the same float (`Float::write_decimal`).
impl Piece for Float {
    #[inline]
    fn emit_to(&self, line: &mut Line) {
        self.write_decimal(&mut |digits: &[u8]| {
            line.bytes(digits);
        });
    }
}

/// A double word in decimal: a clock's ticks, a count past a word.
impl Piece for DWord {
    #[inline]
    fn emit_to(&self, line: &mut Line) {
        self.write_decimal(&mut |digits: &[u8]| {
            line.bytes(digits);
        });
    }
}

impl Piece for Tryte {
    #[inline]
    fn emit_to(&self, line: &mut Line) {
        Word::from(*self).emit_to(line)
    }
}

impl Piece for Trit {
    #[inline]
    fn emit_to(&self, line: &mut Line) {
        Word::from(*self).emit_to(line)
    }
}

impl Piece for B32 {
    #[inline]
    fn emit_to(&self, line: &mut Line) {
        form::word_of(*self).emit_to(line)
    }
}

impl Default for Line {
    fn default() -> Self {
        Self::new()
    }
}

impl Line {
    pub const fn new() -> Line {
        Line { buf: [0; LINE_MAX], len: 0 }
    }

    pub fn as_bytes(&self) -> &[u8] {
        &self.buf[..self.len]
    }

    /// Add `piece`, which writes itself (`Piece`).
    #[inline]
    pub fn emit<P: Piece>(&mut self, piece: P) -> &mut Line {
        piece.emit_to(self);
        self
    }

    /// Add bytes. The length is read and written once: a usize in
    /// memory is four trytes, loaded and stored by helper calls.
    pub fn bytes(&mut self, s: &[u8]) -> &mut Line {
        let len = self.len;
        let n = s.len().min(LINE_MAX - len);
        self.buf[len..len + n].copy_from_slice(&s[..n]);
        self.len = len + n;
        self
    }

    /// Put `n` bytes of `fill` in at `at` (at most the length), moving
    /// what follows along, for a field's padding: what is moved past
    /// `LINE_MAX` is dropped, as `bytes` drops it.
    fn insert(&mut self, at: usize, fill: u8, n: usize) {
        // Saturating: a width can be anything, a wrapped subtraction
        // included, and all of it past the line is dropped.
        let to = at.saturating_add(n).min(LINE_MAX);
        let keep = (LINE_MAX - to).min(self.len - at);
        self.buf.copy_within(at..at + keep, to);
        self.buf[at..to].fill(fill);
        self.len = to + keep;
    }

    pub fn str(&mut self, s: &str) -> &mut Line {
        self.emit(s)
    }

    /// The raw byte `b` (`form::Octet`).
    pub fn byte(&mut self, b: u8) -> &mut Line {
        self.emit(Octet(b))
    }

    /// `s`, then spaces to fill `width` columns (`{s:<width}`), counting
    /// bytes. Kept as it was rather than over `emit(Left(..))`: over the
    /// pieces, a program that calls it carried the field code too (wc
    /// grew into a fifth page, #221).
    pub fn str_left(&mut self, s: &str, width: usize) -> &mut Line {
        self.str(s);
        for _ in s.len()..width {
            self.byte(b' ');
        }
        self
    }

    /// `d` in milliseconds, to the microsecond: 12.345 (`form::Millis`).
    pub fn millis(&mut self, d: crate::time::Duration) -> &mut Line {
        self.emit(Millis(d))
    }

    /// `Millis`'s writing: the seconds and the milliseconds past them
    /// side by side, which is the whole milliseconds without a product
    /// that could overflow; then, below 4,000 seconds, the microseconds.
    fn write_millis(&mut self, d: crate::time::Duration) -> &mut Line {
        let k = Word::new(1000);
        let (secs, micros) = (d.as_secs(), d.subsec_micros());
        if secs > Word::ZERO {
            self.emit(secs).emit(form::Pad0(micros / k, 3));
        } else {
            self.emit(micros / k);
        }
        if secs < Word::new(4000) {
            self.byte(b'.').emit(form::Pad0(micros % k, 3));
        }
        self
    }

    /// What `e` says went wrong.
    pub fn error(&mut self, e: &Error) -> &mut Line {
        self.emit(e)
    }

    /// An IPv4 address as a.b.c.d.
    pub fn ip(&mut self, a: crate::net::Ipv4Addr) -> &mut Line {
        for (i, o) in a.octets().into_iter().enumerate() {
            if i > 0 {
                self.byte(b'.');
            }
            self.emit(usize::from(o));
        }
        self
    }

    /// Write the line to standard output, with a newline, and start
    /// again. Standard output is line buffered, so it goes out now.
    pub fn print(&mut self) -> Result<()> {
        self.end_line();
        let r = stdout().write_all(self.as_bytes()).and_then(|()| stdout().flush());
        self.len = 0;
        r
    }

    /// Write the line to standard error, with a newline, after what
    /// standard output holds, and start again.
    pub fn eprint(&mut self) {
        self.end_line();
        let _ = stdout().flush();
        let _ = stderr().write_all(self.as_bytes());
        self.len = 0;
    }

    /// End the line with a newline, in its last byte when it is full:
    /// a line cut short still ends, so what is written next starts a
    /// line of its own (#223).
    fn end_line(&mut self) {
        let at = self.len.min(LINE_MAX - 1);
        self.buf[at] = b'\n';
        self.len = at + 1;
    }

    /// Write the line to standard output as it is, with no newline, and
    /// start again (`say!`). Standard output is line buffered: it goes
    /// out with the next newline, or when the program ends.
    pub fn put(&mut self) -> Result<()> {
        let r = stdout().write_all(self.as_bytes());
        self.len = 0;
        r
    }

    /// Write the line to standard error as it is, with no newline, after
    /// what standard output holds, and start again (`esay!`).
    pub fn eput(&mut self) {
        let _ = stdout().flush();
        let _ = stderr().write_all(self.as_bytes());
        self.len = 0;
    }
}

#[cfg(test)]
mod form_tests;
#[cfg(test)]
mod line_tests;

#[cfg(test)]
mod tests {
    use super::*;
    use alloc::vec::Vec;

    /// A writer that counts its write calls.
    struct Counted(Vec<u8>, usize);

    impl Write for Counted {
        fn write(&mut self, buf: &[u8]) -> Result<usize> {
            self.1 += 1;
            self.0.write(buf)
        }
    }

    #[test]
    fn copy_writes_a_block_in_three_calls() {
        let data: Vec<u8> = (0..19_683u32).map(|i| (i % 251) as u8).collect();
        let mut out = Counted(Vec::new(), 0);
        assert_eq!(copy(&mut &data[..], &mut out).unwrap(), 19_683);
        assert_eq!((out.0 == data, out.1), (true, 3));
    }

    #[test]
    fn a_buffered_reader_gives_lines() {
        let mut r = BufReader::new(&b"one\ntwo"[..]);
        let mut line = String::new();
        r.read_line(&mut line).unwrap();
        assert_eq!(line, "one\n");
        line.clear();
        r.read_line(&mut line).unwrap();
        assert_eq!(line, "two");
    }
}
