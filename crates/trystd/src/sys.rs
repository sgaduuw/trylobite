//! The kernel underneath: its numbers, its calls and its servers.
//!
//! Every number is include/layout.s's, written out as Rust by build.rs,
//! so `sys::SYS_WRITE` and `sys::E_NOENT` are the kernel's own, and
//! `sys::word::E_NOENT` and `sys::index::PATH_MAX` the same numbers as a
//! `Word` and a `usize`. The calls are assembly, in lib/rust-start.s:
//! `sys` takes each argument as a signed i32, so -1 arrives as -1, and
//! `sysu` takes them unsigned, for an IPv4 address of 2^31 or more.
//! Results that are negative are failures, as in the kernel; the rest of
//! the library turns them into `io::Error`s.
//!
//! The calls' `_w` forms (`call_w`, `ticks_w`, ...) take and give
//! trynum's types (#221). The i32s and u32s the start code takes are
//! converted here, at this edge, and nowhere else: a word argument that
//! does not fit an i32 gives E_INVAL without the call (`call_w`), and a
//! time is a `DWord`, the clock's 54 trits. The forms without `_w` stay
//! for the programs until #223 moves them.

#![allow(dead_code, clippy::all)]

use trynum::{DWord, Word};

include!(concat!(env!("OUT_DIR"), "/layout.rs"));

unsafe extern "C" {
    #[link_name = "sys"]
    fn raw_sys(n: i32, a: i32, b: i32, c: i32, d: i32, e: i32) -> i32;
    #[link_name = "sysw"]
    fn raw_sysw(n: i32, a: i32, b: i32, c: i32, d: i32, e: i32) -> i64;
    #[link_name = "sysu"]
    fn raw_sysu(n: i32, a: u32, b: u32, c: u32, d: u32, e: u32) -> i32;
    #[link_name = "sys_more"]
    fn raw_more(k: i32) -> i32;
    #[link_name = "word_at"]
    fn raw_word_at(address: usize) -> i32;
    #[link_name = "word_split"]
    fn raw_word_split(address: usize) -> u32;
    #[link_name = "word_put"]
    fn raw_word_put(address: usize, low: u32, high: i32);
    #[link_name = "ticks"]
    fn raw_ticks() -> u32;
    #[link_name = "sleep_until"]
    fn raw_sleep_until(low: u32, high: i32);
    #[link_name = "alarm_until"]
    fn raw_alarm_until(low: u32, high: i32);
    #[link_name = "argc"]
    fn raw_argc() -> i32;
    #[link_name = "argv"]
    fn raw_argv() -> *const *const u8;
    #[link_name = "envp"]
    fn raw_envp() -> *const u8;
    fn exit(code: i32) -> !;
}

/// System call `n` with up to five arguments, each taken signed: the
/// call's a0.
pub fn call(n: i32, args: &[i32]) -> i32 {
    let a = |k: usize| args.get(k).copied().unwrap_or(0);
    // SAFETY: `sys` is the start code's system call entry, which takes
    // any five values; a bad address is the kernel's to refuse.
    unsafe { raw_sys(n, a(0), a(1), a(2), a(3), a(4)) }
}

/// System call `n` with up to five word arguments, each taken signed:
/// the call's a0. The entry takes an i32 for each, so an argument (or a
/// call number) that does not fit one gives E_INVAL, and the call is
/// not made. Not inlined: a program carries this check once.
#[inline(never)]
pub fn call_w(n: Word, args: &[Word]) -> Word {
    let mut a = [0; 5];
    for (slot, w) in a.iter_mut().zip(args) {
        match w.to_i32() {
            Some(v) => *slot = v,
            None => return word::E_INVAL,
        }
    }
    let Some(n) = n.to_i32() else {
        return word::E_INVAL;
    };
    // SAFETY: as `call`'s.
    Word::new(unsafe { raw_sysw(n, a[0], a[1], a[2], a[3], a[4]) })
}

/// An i32 from the start code as a word: every one is in range.
#[inline]
pub(crate) fn from_i32(v: i32) -> Word {
    Word::new(v.into())
}

/// The word whose low 32 bits are `low` and whose rest is `high`, as
/// the start code splits a word that may not fit an i32 (rt$split).
#[inline]
fn join(low: u32, high: i32) -> Word {
    from_i32(high) * Word::new(1 << 32) + Word::new(low.into())
}

/// A length, an index or an address as a word, for a call's argument.
/// Every address of a process is under 2^31 (USER_TOP).
#[inline]
pub fn len_w(n: usize) -> Word {
    Word::from_usize(n).unwrap_or(Word::MAX)
}

/// The same with the arguments taken unsigned, so that an address of
/// 2^31 or more stays positive.
pub fn callu(n: i32, args: &[u32]) -> i32 {
    let a = |k: usize| args.get(k).copied().unwrap_or(0);
    // SAFETY: as `call`'s.
    unsafe { raw_sysu(n, a(0), a(1), a(2), a(3), a(4)) }
}

/// What the last call left in a1 (`k` = 0), a2 or a3: the further
/// results of a call that has several, such as lookup's version.
pub fn more(k: i32) -> i32 {
    // Another k than 0, 1 or 2 loads the word at tp + 3k: it reads some
    // word or faults (the kernel ends the process), and never writes.
    // SAFETY: assumes k is 0, 1 or 2, as the library passes: sys_more
    // then reads one of this thread's words at tp.
    unsafe { raw_more(k) }
}

/// `more`'s word: what the last call left in a1 (`k` = 0), a2 or a3,
/// cut to an i32 as the start code keeps it.
pub fn more_w(k: usize) -> Word {
    // SAFETY: as `more`'s, with k at most 2.
    from_i32(unsafe { raw_more(k.min(2).try_into().unwrap_or(0)) })
}

/// The word at an aligned address in this process's memory.
pub fn word_at(address: usize) -> i32 {
    // SAFETY: assumes an aligned address of this process's, as `Words`
    // passes. Any other is a load the assembly makes on its own: it reads
    // a word or faults (the kernel ends the process); it never writes.
    unsafe { raw_word_at(address) }
}

/// The word at an aligned address whole, past what an i32 holds: a
/// count of ticks, Unix seconds.
pub fn word_at_i64(address: usize) -> i64 {
    // SAFETY: as `word_at`'s.
    let low = unsafe { raw_word_split(address) };
    ((more(0) as i64) << 32) | low as i64
}

/// The word at an aligned address in this process's memory, whole.
pub fn word_at_w(address: usize) -> Word {
    // SAFETY: as `word_at`'s.
    let low = unsafe { raw_word_split(address) };
    join(low, more(0))
}

/// Store `w` whole at an aligned address.
pub fn put_word_i64(address: usize, w: i64) {
    // SAFETY: as `word_at`'s, for a store.
    unsafe { raw_word_put(address, w as u32, (w >> 32) as i32) }
}

/// Store `w` at an aligned address.
pub fn put_word_w(address: usize, w: Word) {
    put_word_i64(address, w.to_i64())
}

/// The time CSR: ticks since boot, the clock for intervals. The clock
/// counts in 54 trits, two words (lib/rust-start.s, ticks), and an i64
/// holds every time the emulator counts to: it stops at 3^39 - 1
/// (detrytus platform.md, Time).
pub fn ticks() -> i64 {
    // SAFETY: `ticks` reads the time CSR; it has no arguments.
    let low = unsafe { raw_ticks() };
    let word = ((more(0) as i64) << 32) | low as i64;
    more(1) as i64 * TIMEH_TICKS + word
}

/// What a tick of the clock's high word is worth: 3^27 ticks.
fn timeh() -> DWord {
    DWord::new(TIMEH_TICKS.into())
}

/// The time CSR as a double word: its low and high words, as `ticks`.
pub fn ticks_w() -> DWord {
    // SAFETY: as `ticks`'s.
    let low = unsafe { raw_ticks() };
    let word = join(low, more(0));
    DWord::from(from_i32(more(1))) * timeh() + DWord::from(word)
}

/// A time as the start code takes one: the i64 of its ticks, which
/// holds every time the emulator counts to (`ticks`). Past an i64, the
/// nearest end of it, which the clock never reaches.
fn wide(t: DWord) -> i64 {
    let t = t.clamp(DWord::new(i64::MIN.into()), DWord::new(i64::MAX.into()));
    // The remainder truncates, so it runs to ±(3^27 - 1): balance it into
    // a word, as the clock's own low word is. Then both parts are words
    // (high is under 2^63 / 3^27), and high * 3^27 + low is t.
    let (mut high, mut low) = (t / timeh(), t % timeh());
    let most = DWord::from(Word::MAX);
    if low > most {
        low = low - timeh();
        high = high + DWord::ONE;
    } else if low < -most {
        low = low + timeh();
        high = high - DWord::ONE;
    }
    // to_word cannot fail: both are words, as above. Near an i64's end,
    // high * 3^27 alone can pass it; the sum is t, so wrapping is exact.
    let part = |d: DWord| d.to_word().unwrap_or(Word::ZERO).to_i64();
    part(high).wrapping_mul(TIMEH_TICKS).wrapping_add(part(low))
}

/// Wait until the time CSR reaches `until` (SYS_SLEEP, absolute).
pub fn sleep_until(until: i64) {
    // SAFETY: sleep_until takes any time, as its two halves.
    unsafe { raw_sleep_until(until as u32, (until >> 32) as i32) }
}

/// `sleep_until` with the time as a double word.
pub fn sleep_until_w(until: DWord) {
    sleep_until(wide(until))
}

/// Have `receive` give a NOTE_ALARM notice once the time CSR reaches
/// `until` (SYS_ALARM, absolute), in place of any alarm set before.
pub fn alarm_until(until: i64) {
    // SAFETY: as `sleep_until`'s.
    unsafe { raw_alarm_until(until as u32, (until >> 32) as i32) }
}

/// `alarm_until` with the time as a double word.
pub fn alarm_until_w(until: DWord) {
    alarm_until(wide(until))
}

// --- serving ------------------------------------------------------------------

/// What `receive` gave: a call to answer, or a notice from the kernel.
#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
pub enum Received {
    /// Process `from` called with these words (its a2..a4), and waits
    /// for `reply`.
    Call { from: i32, words: [i32; 3] },
    /// A NOTE_ notice and its word (FROM_KERNEL).
    Notice { note: i32, about: i32 },
}

/// `Received` in words, as `receive_w` gives it.
#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
pub enum ReceivedW {
    /// Process `from` called with these words (its a2..a4), and waits
    /// for `reply_w`.
    Call { from: Word, words: [Word; 3] },
    /// A NOTE_ notice and its word (FROM_KERNEL).
    Notice { note: Word, about: Word },
}

/// Take a name, 0-ended, for a server speaking protocol `version`
/// (SYS_REGISTER), so that clients find it with `Server`.
pub fn register(name: &'static [u8], version: i32) -> crate::io::Result<()> {
    check(call(SYS_REGISTER, &[name.as_ptr() as i32, version])).map(|_| ())
}

/// `register` with a word for the version.
pub fn register_w(name: &'static [u8], version: Word) -> crate::io::Result<()> {
    check_w(call_w(word::SYS_REGISTER, &[len_w(name.as_ptr() as usize), version])).map(|_| ())
}

/// Wait for a call or a notice (SYS_RECEIVE).
pub fn receive() -> Received {
    let from = call(SYS_RECEIVE, &[]);
    let words = [more(0), more(1), more(2)];
    if from == FROM_KERNEL {
        Received::Notice { note: words[0], about: words[1] }
    } else {
        Received::Call { from, words }
    }
}

/// `receive` in words.
pub fn receive_w() -> ReceivedW {
    let from = call_w(word::SYS_RECEIVE, &[]);
    let words = [more_w(0), more_w(1), more_w(2)];
    if from == word::FROM_KERNEL {
        ReceivedW::Notice { note: words[0], about: words[1] }
    } else {
        ReceivedW::Call { from, words }
    }
}

/// Answer the call of process `to` with `value` (SYS_REPLY).
pub fn reply(to: i32, value: i32) -> crate::io::Result<()> {
    check(call(SYS_REPLY, &[to, value])).map(|_| ())
}

/// `reply` in words.
pub fn reply_w(to: Word, value: Word) -> crate::io::Result<()> {
    check_w(call_w(word::SYS_REPLY, &[to, value])).map(|_| ())
}

/// Copy `data` to `at` in the memory of process `to`, whose call this
/// process holds (SYS_COPYOUT).
pub fn copy_out(to: i32, data: &[u8], at: i32) -> crate::io::Result<()> {
    check(call(SYS_COPYOUT, &[to, data.as_ptr() as i32, at, data.len() as i32])).map(|_| ())
}

/// `copy_out` in words.
pub fn copy_out_w(to: Word, data: &[u8], at: Word) -> crate::io::Result<()> {
    let args = [to, len_w(data.as_ptr() as usize), at, len_w(data.len())];
    check_w(call_w(word::SYS_COPYOUT, &args)).map(|_| ())
}

/// Fill `buf` from `at` in the memory of process `from`, whose call this
/// process holds (SYS_COPYIN): a name or a request's words, as the file
/// server reads a path.
pub fn copy_in(from: i32, at: i32, buf: &mut [u8]) -> crate::io::Result<()> {
    check(call(SYS_COPYIN, &[from, at, buf.as_mut_ptr() as i32, buf.len() as i32])).map(|_| ())
}

/// `copy_in` in words.
pub fn copy_in_w(from: Word, at: Word, buf: &mut [u8]) -> crate::io::Result<()> {
    let args = [from, at, len_w(buf.as_mut_ptr() as usize), len_w(buf.len())];
    check_w(call_w(word::SYS_COPYIN, &args)).map(|_| ())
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

/// End the process with exit code `code`, as it is.
pub(crate) fn exit_now(code: i32) -> ! {
    // SAFETY: exit takes any code and does not return.
    unsafe { exit(code) }
}

/// A call's result as a `Result`: the error for a negative one.
pub fn check(r: i32) -> crate::io::Result<i32> {
    if r < 0 {
        Err(crate::io::Error::from_raw(r))
    } else {
        Ok(r)
    }
}

/// `check` in words.
pub fn check_w(r: Word) -> crate::io::Result<Word> {
    if r < Word::ZERO {
        Err(crate::io::Error::from_raw_w(r))
    } else {
        Ok(r)
    }
}

/// A call to server `pid` (SYS_CALL): operation `op`, then up to three
/// more arguments, signed.
pub fn server_call(pid: i32, op: i32, args: &[i32]) -> crate::io::Result<i32> {
    let a = |k: usize| args.get(k).copied().unwrap_or(0);
    check(call(SYS_CALL, &[pid, op, a(0), a(1), a(2)]))
}

/// `server_call` in words.
pub fn server_call_w(pid: Word, op: Word, args: &[Word]) -> crate::io::Result<Word> {
    let a = |k: usize| args.get(k).copied().unwrap_or(Word::ZERO);
    check_w(call_w(word::SYS_CALL, &[pid, op, a(0), a(1), a(2)]))
}

/// A server, looked up by name once and then remembered: its process
/// number, or why there is none.
pub struct Server {
    name: &'static [u8],
    protocol: i32,
    pid: core::cell::Cell<i32>,
}

// SAFETY: assumes no two threads look up one server at once, which
// threads no longer guarantee: two first lookups race on `pid`.
unsafe impl Sync for Server {}

/// A process number that no lookup gives: not looked up yet.
const UNKNOWN: i32 = i32::MIN;

impl Server {
    /// `name` ends with 0.
    pub const fn new(name: &'static [u8], protocol: i32) -> Server {
        Server {
            name,
            protocol,
            pid: core::cell::Cell::new(UNKNOWN),
        }
    }

    /// The server's process number, E_NOPROC when there is none or it
    /// speaks another protocol than ours.
    pub fn pid(&self) -> crate::io::Result<i32> {
        if self.pid.get() == UNKNOWN {
            let pid = call(SYS_LOOKUP, &[self.name.as_ptr() as i32, LOOKUP_NOW]);
            let ok = pid >= 0 && more(0) == self.protocol;
            self.pid.set(if ok { pid } else { E_NOPROC });
        }
        check(self.pid.get())
    }

    /// `pid` as a word. The lookup stays `pid`'s until #223, so that a
    /// program that does not use the words carries none of them.
    pub fn pid_w(&self) -> crate::io::Result<Word> {
        self.pid().map(from_i32)
    }

    /// A call to it: operation `op` and up to three arguments, signed.
    pub fn call(&self, op: i32, args: &[i32]) -> crate::io::Result<i32> {
        server_call(self.pid()?, op, args)
    }

    /// `call` in words.
    pub fn call_w(&self, op: Word, args: &[Word]) -> crate::io::Result<Word> {
        server_call_w(self.pid_w()?, op, args)
    }

    /// The same with unsigned arguments (an IPv4 address).
    pub fn callu(&self, op: i32, args: &[u32]) -> crate::io::Result<i32> {
        let pid = self.pid()?;
        let a = |k: usize| args.get(k).copied().unwrap_or(0);
        check(callu(SYS_CALL, &[pid as u32, op as u32, a(0), a(1), a(2)]))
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
            return Err(crate::io::Error::from_raw_w(word::E_NAMETOOLONG));
        }
        if path.contains(&0) {
            return Err(crate::io::Error::from_raw_w(word::E_INVAL));
        }
        let mut buf = [0u8; index::PATH_MAX + 1];
        buf[..path.len()].copy_from_slice(path);
        Ok(CPath { buf })
    }

    pub fn ptr(&self) -> i32 {
        self.buf.as_ptr() as i32
    }

    /// Its address, for a call's argument.
    pub fn ptr_w(&self) -> Word {
        len_w(self.buf.as_ptr() as usize)
    }
}

/// Room for `N` words, aligned, in a buffer of trytes: where a call
/// leaves words (stat, statfs) for `word` to read.
pub struct Words<const T: usize> {
    buf: [u8; T],
}

impl<const T: usize> Words<T> {
    pub fn new() -> Self {
        Words { buf: [0; T] }
    }

    /// The first word's address: a multiple of 3, past the buffer's
    /// first tryte, so that the word's lower tryte is in the buffer too.
    pub fn ptr(&self) -> usize {
        let a = self.buf.as_ptr() as usize + 1;
        a + (3 - a % 3) % 3
    }

    /// Its address as a word, for a call's argument.
    pub fn ptr_w(&self) -> Word {
        len_w(self.ptr())
    }

    /// The word at offset `at` (in trytes, a multiple of 3).
    pub fn word(&self, at: i32) -> i32 {
        word_at(self.ptr() + at as usize)
    }

    /// The word at offset `at` (in trytes, a multiple of 3), whole.
    pub fn word_w(&self, at: usize) -> Word {
        word_at_w(self.ptr() + at)
    }

    /// The time in the words at offsets `low` and `high`, its low and
    /// high words, as a double word.
    pub fn time_w(&self, low: usize, high: usize) -> DWord {
        DWord::from(self.word_w(high)) * timeh() + DWord::from(self.word_w(low))
    }

    /// Store `w` at offset `at`.
    pub fn set_word_w(&mut self, at: usize, w: Word) {
        put_word_w(self.ptr() + at, w)
    }

    /// The tryte at offset `at`.
    pub fn tryte_w(&self, at: usize) -> u8 {
        self.trytes_w(at, 1)[0]
    }

    /// `n` trytes from offset `at`.
    pub fn trytes_w(&self, at: usize, n: usize) -> &[u8] {
        let start = self.ptr() - self.buf.as_ptr() as usize + at;
        &self.buf[start..start + n]
    }

    /// The same, whole, for a word past what an i32 holds.
    pub fn word_i64(&self, at: i32) -> i64 {
        word_at_i64(self.ptr() + at as usize)
    }

    /// The time in the words at offsets `low` and `high`, its low and
    /// high words (a time is two: TIMEH_TICKS), as an i64.
    pub fn time_i64(&self, low: i32, high: i32) -> i64 {
        self.word_i64(high) * TIMEH_TICKS + self.word_i64(low)
    }

    /// Store `w` at offset `at`: words a call takes (utimes).
    pub fn set_word_i64(&mut self, at: i32, w: i64) {
        put_word_i64(self.ptr() + at as usize, w)
    }

    /// The tryte at offset `at`, a code point of a string the call left.
    pub fn tryte(&self, at: i32) -> u8 {
        self.trytes(at, 1)[0]
    }

    /// `n` trytes from offset `at`: a string the call left.
    pub fn trytes(&self, at: i32, n: usize) -> &[u8] {
        let start = self.ptr() - self.buf.as_ptr() as usize + at as usize;
        &self.buf[start..start + n]
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// `wide` keeps every time an i64 holds, whichever side of a word its
    /// remainder of 3^27 falls, and clamps the rest to an i64's ends.
    #[test]
    fn wide_keeps_the_time() {
        let h = 3_812_798_742_493; // +H27; 3^27 is 2h + 1
        let past = 5 * (2 * h + 1) + h + 7;
        for t in [0, 1, -1, h, h + 1, -h - 1, 2 * h + 1, past, -past] {
            assert_eq!(wide(DWord::new(t.into())), t);
        }
        assert_eq!(wide(DWord::MAX), 9_223_372_036_854_775_807);
        assert_eq!(wide(DWord::MIN), -9_223_372_036_854_775_808);
    }
}
