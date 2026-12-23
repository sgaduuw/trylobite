//! The kernel underneath: its numbers, its calls and its servers.
//!
//! Every number is include/layout.s's, written out as Rust by build.rs,
//! so `sys::SYS_WRITE` and `sys::E_NOENT` are the kernel's own, and
//! `sys::word::E_NOENT` and `sys::index::PATH_MAX` the same numbers as a
//! `Word` and a `usize`. Every call goes through crates/trysys, which
//! gives the kernel its number and arguments as whole words and takes
//! its results whole (#241), or for a read, a write and the heap's
//! break, in registers, as each value fits 32 bits (#223, PR 8b);
//! `thread::sleep`'s tick sleep alone takes the start code's (#223,
//! decision 19). Results that are negative are failures, as
//! in the kernel; the rest of the library turns them into `io::Error`s.
//! A time is a `DWord`, the clock's 54 trits.

#![allow(dead_code, clippy::all)]

use core::sync::atomic::{AtomicI32, Ordering};
use trynum::{DWord, Word};

include!(concat!(env!("OUT_DIR"), "/layout.rs"));

unsafe extern "C" {
    #[link_name = "ticks"]
    fn raw_ticks();
    #[link_name = "argc"]
    fn raw_argc() -> i32;
    #[link_name = "argv"]
    fn raw_argv() -> *const *const u8;
    #[link_name = "envp"]
    fn raw_envp() -> *const u8;
    // ABI: detrytus docs/rust.md declares these over `i64`, and `Word` is
    // `repr(transparent)` over its `i64`, as trysys has them.
    #[link_name = "detrytus.lw"]
    fn lw(p: *const u8) -> Word;
    #[link_name = "detrytus.sw"]
    fn sw(p: *mut u8, w: Word);
}

// The calls are trysys's (#241): number, arguments and results whole, and
// a call a caught signal cut short made again.
pub use trysys::{call, more};

/// An i32 from the start code as a word: every one is in range.
#[inline]
pub(crate) fn from_i32(v: i32) -> Word {
    Word::new(v.into())
}

/// A length, an index or an address as a word, for a call's argument.
/// Every address of a process is under 2^31 (USER_TOP).
#[inline]
pub fn len(n: usize) -> Word {
    Word::from_usize(n).unwrap_or(Word::MAX)
}

/// The word at an aligned address in this process's memory, whole.
pub fn word_at(address: usize) -> Word {
    // SAFETY: assumes an aligned address of this process's, as `Words`
    // passes. Any other is a load the machine makes on its own: it reads
    // a word or faults (the kernel ends the process); it never writes.
    unsafe { lw(address as *const u8) }
}

/// Store `w` at an aligned address.
pub fn put_word(address: usize, w: Word) {
    // SAFETY: as `word_at`'s, for a store to this process's memory.
    unsafe { sw(address as *mut u8, w) }
}

/// The time CSR as a double word: ticks since boot, the clock for
/// intervals. The start code reads its two words so that they agree, and
/// leaves them in this thread's words, where `more` reads them.
pub fn ticks() -> DWord {
    // SAFETY: `ticks` reads the time CSR into this thread's own words at
    // tp; it has no arguments.
    unsafe { raw_ticks() };
    DWord::from_words(more(1), more(0))
}

/// Wait until the time CSR reaches `until` (SYS_SLEEP, absolute), its
/// two words as the kernel takes them. call makes a call a signal cut
/// short again.
pub fn sleep_until(until: DWord) {
    let (high, low) = until.words();
    call(word::SYS_SLEEP, &[low, high]);
}

/// Have `receive` give a NOTE_ALARM notice once the time CSR reaches
/// `until` (SYS_ALARM, absolute), in place of any alarm set before.
pub fn alarm_until(until: DWord) {
    let (high, low) = until.words();
    call(word::SYS_ALARM, &[low, high, word::ALARM_NOTICE]);
}

// --- serving ------------------------------------------------------------------

/// What `receive` gave: a call to answer, or a notice from the kernel.
#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
pub enum Received {
    /// Process `from` called with these words (its a2..a5), and waits
    /// for `reply`: a descriptor call's are the operation, the handle,
    /// and its two arguments. `from` is the thread that called, which
    /// `reply` and the copies name; `process` is its process, the same
    /// number unless a thread past the first called.
    Call { from: Word, process: Word, words: [Word; 4] },
    /// A NOTE_ notice and its word (FROM_KERNEL).
    Notice { note: Word, about: Word },
}

/// Take a name, 0-ended, for a server speaking protocol `version`
/// (SYS_REGISTER), so that clients find it with `Server`.
pub fn register(name: &'static [u8], version: Word) -> crate::io::Result<()> {
    check(call(word::SYS_REGISTER, &[len(name.as_ptr() as usize), version])).map(|_| ())
}

/// Wait for a call or a notice (SYS_RECEIVE).
pub fn receive() -> Received {
    let from = call(word::SYS_RECEIVE, &[]);
    let words = [more(0), more(1), more(2), more(3)];
    if from == word::FROM_KERNEL {
        Received::Notice { note: words[0], about: words[1] }
    } else {
        Received::Call { from, process: more(4), words }
    }
}

/// Answer the call of process `to` with `value` (SYS_REPLY).
pub fn reply(to: Word, value: Word) -> crate::io::Result<()> {
    check(call(word::SYS_REPLY, &[to, value])).map(|_| ())
}

/// Copy `data` to `at` in the memory of process `to`, whose call this
/// process holds (SYS_COPYOUT).
pub fn copy_out(to: Word, data: &[u8], at: Word) -> crate::io::Result<()> {
    let args = [to, len(data.as_ptr() as usize), at, len(data.len())];
    check(call(word::SYS_COPYOUT, &args)).map(|_| ())
}

/// Fill `buf` from `at` in the memory of process `from`, whose call this
/// process holds (SYS_COPYIN): a name or a request's words, as the file
/// server reads a path.
pub fn copy_in(from: Word, at: Word, buf: &mut [u8]) -> crate::io::Result<()> {
    let args = [from, at, len(buf.as_mut_ptr() as usize), len(buf.len())];
    check(call(word::SYS_COPYIN, &args)).map(|_| ())
}

/// As `copy_in`, for the `n` trytes of words at `at`, a word's address, so
/// from the tryte below it: into `words`, for its `word` to read.
pub fn copy_in_words<const T: usize>(from: Word, at: Word, n: usize, words: &mut Words<T>) -> crate::io::Result<()> {
    // `Words` leaves up to three trytes unused before its first word.
    assert!(n + 4 <= T);
    let args = [from, at - Word::ONE, words.ptr() - Word::ONE, len(n)];
    check(call(word::SYS_COPYIN, &args)).map(|_| ())
}

/// How many arguments main has, as the start code laid them out.
pub(crate) fn argc() -> usize {
    // SAFETY: argc reads what the start code saved at entry.
    let n = unsafe { raw_argc() };
    // The start code counts the strings it laid out: never negative.
    debug_assert!(n >= 0);
    n as usize
}

pub(crate) fn argv() -> *const *const u8 {
    // SAFETY: as `argc`'s.
    unsafe { raw_argv() }
}

/// The environment block the program started with (spawn's a2).
pub(crate) fn envp() -> *const u8 {
    // SAFETY: as `argc`'s.
    unsafe { raw_envp() }
}

/// A call's result as a `Result`: the error for a negative one.
pub fn check(r: Word) -> crate::io::Result<Word> {
    if r < Word::ZERO {
        Err(crate::io::Error::from_raw(r))
    } else {
        Ok(r)
    }
}

/// A call to server `pid` (SYS_CALL): operation `op`, then up to three
/// more arguments.
pub fn server_call(pid: Word, op: Word, args: &[Word]) -> crate::io::Result<Word> {
    let a = |k: usize| args.get(k).copied().unwrap_or(Word::ZERO);
    check(call(word::SYS_CALL, &[pid, op, a(0), a(1), a(2)]))
}

/// A server, looked up by name once and then remembered: its process
/// number, or why there is none.
pub struct Server {
    name: &'static [u8],
    protocol: i32,
    // Atomic, as threads share a Server: two first lookups may race; each
    // uses its own answer and either may be the one remembered, so Relaxed
    // is enough. A process number is a slot's, under NPROC, so an i32 holds
    // it: a 32-bit atomic is the widest the target has.
    pid: AtomicI32,
}

/// A process number that no lookup gives: not looked up yet.
const UNKNOWN: i32 = i32::MIN;

impl Server {
    /// `name` ends with 0.
    pub const fn new(name: &'static [u8], protocol: i32) -> Server {
        Server {
            name,
            protocol,
            pid: AtomicI32::new(UNKNOWN),
        }
    }

    /// The server's process number, E_NOPROC when there is none or it
    /// speaks another protocol than ours. The version is read whole
    /// (#223): cut to an i32, 2^32 + 5 would pass for 5.
    pub fn pid(&self) -> crate::io::Result<Word> {
        let mut pid = self.pid.load(Ordering::Relaxed);
        if pid == UNKNOWN {
            let found = call(word::SYS_LOOKUP, &[len(self.name.as_ptr() as usize), word::LOOKUP_NOW]);
            let ok = found >= Word::ZERO && more(0) == from_i32(self.protocol);
            pid = if ok { found.to_i32().unwrap_or(E_NOPROC) } else { E_NOPROC };
            self.pid.store(pid, Ordering::Relaxed);
        }
        check(from_i32(pid))
    }

    /// A call to it: operation `op` and up to three arguments.
    pub fn call(&self, op: Word, args: &[Word]) -> crate::io::Result<Word> {
        server_call(self.pid()?, op, args)
    }
}

pub static CONSOLE: Server = Server::new(b"console\0", CONSOLE_PROTOCOL);
pub static FS: Server = Server::new(b"fs\0", FS_PROTOCOL);
pub static IP: Server = Server::new(b"ip\0", IP_PROTOCOL);
pub static NET: Server = Server::new(b"net\0", NET_PROTOCOL);
pub static PIPE: Server = Server::new(b"pipe\0", PIPE_PROTOCOL);

/// A path as the file server takes it: its bytes, then 0, in a buffer
/// on the stack. E_NAMETOOLONG past PATH_MAX, E_INVAL for a 0 inside.
pub struct CPath {
    buf: [u8; index::PATH_MAX + 1],
}

impl CPath {
    pub fn new(path: &[u8]) -> crate::io::Result<CPath> {
        if path.len() > index::PATH_MAX {
            return Err(crate::io::Error::from_raw(word::E_NAMETOOLONG));
        }
        if path.contains(&0) {
            return Err(crate::io::Error::from_raw(word::E_INVAL));
        }
        let mut buf = [0u8; index::PATH_MAX + 1];
        buf[..path.len()].copy_from_slice(path);
        Ok(CPath { buf })
    }

    /// Its address, for a call's argument.
    pub fn ptr(&self) -> Word {
        len(self.buf.as_ptr() as usize)
    }
}

/// Room for `N` words, aligned, in a buffer of trytes: where a call
/// leaves words (stat, statfs) for `word` to read.
/// Read them out before it moves: where the first word is depends on the
/// buffer's own address, so one that has moved may be read shifted.
pub struct Words<const T: usize> {
    buf: [u8; T],
}

impl<const T: usize> Words<T> {
    pub fn new() -> Self {
        Words { buf: [0; T] }
    }

    /// The first word's address: a multiple of 3, past the buffer's
    /// first tryte, so that the word's lower tryte is in the buffer too.
    fn addr(&self) -> usize {
        let a = self.buf.as_ptr() as usize + 1;
        a + (3 - a % 3) % 3
    }

    /// Its address as a word, for a call's argument.
    pub fn ptr(&self) -> Word {
        len(self.addr())
    }

    /// The word at offset `at` (in trytes, a multiple of 3), whole.
    pub fn word(&self, at: usize) -> Word {
        word_at(self.addr() + at)
    }

    /// The time in the words at offsets `low` and `high`, its low and
    /// high words, as a double word.
    pub fn time(&self, low: usize, high: usize) -> DWord {
        DWord::from_words(self.word(high), self.word(low))
    }

    /// Store `w` at offset `at`.
    pub fn set_word(&mut self, at: usize, w: Word) {
        put_word(self.addr() + at, w)
    }

    /// The tryte at offset `at`, a code point of a string the call left.
    pub fn tryte(&self, at: usize) -> u8 {
        self.trytes(at, 1)[0]
    }

    /// `n` trytes from offset `at`: a string the call left.
    pub fn trytes(&self, at: usize, n: usize) -> &[u8] {
        let start = self.addr() - self.buf.as_ptr() as usize + at;
        &self.buf[start..start + n]
    }
}
