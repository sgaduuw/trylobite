//! The kernel's calls, in whole words through crates/trysys, as the file
//! server has them (servers/fsd/src/sys.rs), and the leaves of
//! servers/ipd/ipd.s. A number read from trytes with their signs comes
//! back through memory, with detrytus' word builtins, in a buffer
//! servers/ipd/ipd.s lays out word-aligned, which Rust cannot do itself.

use crate::layout::*;
use trynum::Word;

unsafe extern "C" {
    /// The Internet checksum of `n` octets at `p`, starting from the sum
    /// `start` (servers/ipd/ip_sum.s).
    fn ip_sum(p: *const u8, n: i32, start: i32) -> i32;
    /// Copy `n` trytes from `from` to `to` as through a temporary, so the
    /// two may overlap either way (servers/ipd/ip_copy.s).
    fn ip_tcopy(from: *const u8, to: *mut u8, n: i32);
    /// The `n` trytes at `p`, each with its sign, as base 256: a word at
    /// `out` (servers/ipd/ipd.s).
    fn ip_tgetn(p: *const u8, n: i32, out: *mut u8);
    /// `v` as `n` trytes at `p`, by rem and div by 256 (servers/ipd/ipd.s).
    fn ip_tputn(p: *mut u8, v: i32, n: i32);
    /// The number in the `n` octets at `p`, 2 to 4, most significant
    /// first (servers/ipd/ip_order.s).
    fn ip_ngetn(p: *const u8, n: i32) -> u32;
    /// `v` as `n` octets at `p`, 2 to 4, most significant first
    /// (servers/ipd/ip_order.s).
    fn ip_nputn(p: *mut u8, v: u32, n: i32);
    #[link_name = "detrytus.csrr"]
    fn csrr(csr: i32) -> i64;
    #[link_name = "detrytus.lw"]
    fn lw(p: *const u8) -> i64;
    /// The word-aligned buffer (servers/ipd/ipd.s).
    static ip_words: u8;
}

/// A word the server holds as an i64 until its own move to trynum.
#[inline(always)]
fn w(v: i64) -> Word {
    // Every i64 the server passes is a word: a call's result, a word a
    // message carried, a constant, or an address. A client's address with
    // a piece's offset on it (held.rs) may step past a word's end: the
    // join wraps it to an address the kernel refuses with E_FAULT, as any
    // bad one.
    // SAFETY: as above. Not Word::new: its panic would end the server.
    unsafe { Word::from_i64_unchecked(v) }
}

/// System call `n`: its a0, whole.
pub fn call(n: i64, a1: i64, a2: i64, a3: i64, a4: i64, a5: i64) -> i64 {
    trysys::call(w(n), &[w(a1), w(a2), w(a3), w(a4), w(a5)]).to_i64()
}

/// What the last call left in a1 (k = 0) to a5 (k = 4), whole.
pub fn more(k: usize) -> i64 {
    trysys::more(k).to_i64()
}

pub fn exit(code: i64) -> ! {
    trysys::exit(w(code))
}

/// A message receive gave: who sent it (FROM_KERNEL for a notice), its
/// operation (or the notice's NOTE_) and its words after that.
#[derive(Clone, Copy)]
pub struct Message {
    pub from: i64,
    pub op: i64,
    pub a: [i64; 3],
}

/// Wait for a call or a notice.
pub fn receive() -> Message {
    let from = call(SYS_RECEIVE, 0, 0, 0, 0, 0);
    Message { from, op: more(0), a: [more(1), more(2), more(3)] }
}

/// Answer the call of `to` with four words: 0, E_NOPROC.
pub fn reply(to: i64, answer: [i64; 4]) -> i64 {
    let [a, b, c, d] = answer;
    call(SYS_REPLY, to, a, b, c, d)
}

/// Copy `n` trytes from `from` in process `pid`, whose call is held, to
/// `to`: 0, E_NOPROC, E_FAULT (an address the process does not have).
pub fn copyin(pid: i64, from: i64, to: *mut u8, n: usize) -> i64 {
    call(SYS_COPYIN, pid, from, addr(to), n as i64, 0)
}

/// Copy `n` trytes from `from` to `to` in process `pid`: as copyin.
pub fn copyout(pid: i64, from: *const u8, to: i64, n: usize) -> i64 {
    call(SYS_COPYOUT, pid, addr(from), to, n as i64, 0)
}

/// Reserve a descriptor of process `pid`'s for a handle to come: the
/// descriptor, E_MFILE, E_NOPROC.
pub fn reserve(pid: i64) -> i64 {
    call(SYS_RESERVE, pid, 0, 0, 0, 0)
}

/// Put handle `handle` in process `pid`'s descriptor `fd`, reserved
/// before: the descriptor, or why not.
pub fn fill(pid: i64, fd: i64, handle: usize) -> i64 {
    call(SYS_FILL, pid, fd, handle as i64, 0, 0)
}

/// Make block window `k`: 0, E_INVAL, E_NOMEM.
pub fn window(k: i64) -> i64 {
    call(SYS_WINDOW, k, 0, 0, 0, 0)
}

/// Make the heap reach `end` (BRK_QUERY only asks): the break, E_NOMEM.
pub fn brk(end: i64) -> i64 {
    call(SYS_BRK, end, 0, 0, 0, 0)
}

/// A NOTE_ALARM notice when the clock reaches the time whose low and
/// high words are `low` and `high` (NO_ALARM, 0 cancels it): 0, E_INVAL.
pub fn alarm(low: i64, high: i64) -> i64 {
    call(SYS_ALARM, low, high, ALARM_NOTICE, 0, 0)
}

/// The wall clock, the `time` CSR (detrytus isa.md 8.2): its low word,
const CSR_TIME: i32 = -8747;
/// ... and its high word, `timeh`.
const CSR_TIMEH: i32 = -8744;

/// The clock in ticks, its low and high words (TIMEH_TICKS), read high,
/// low, high until the high word held, so that the two agree.
pub fn now() -> (i64, i64) {
    loop {
        let high = unsafe { csrr(CSR_TIMEH) };
        let low = unsafe { csrr(CSR_TIME) };
        if unsafe { csrr(CSR_TIMEH) } == high {
            return (low, high);
        }
    }
}

/// The clock's low word alone, as the assembly server read it for a
/// round trip or a first sequence number.
pub fn time() -> i64 {
    unsafe { csrr(CSR_TIME) }
}

/// The time `ticks` from now (0 <= ticks, a word), its low and high
/// words: a low word that passes the largest word wraps, as the machine's
/// add does, and carries into the high (the assembly server's ip_later).
pub fn later(ticks: i64) -> (i64, i64) {
    let (low, high) = now();
    let at = low + ticks;
    if at > TIMEH_TICKS / 2 { (at - TIMEH_TICKS, high + 1) } else { (at, high) }
}

/// The Internet checksum of the `n` octets at `p`, starting from `start`.
pub fn sum(p: *const u8, n: usize, start: u32) -> i64 {
    unsafe { ip_sum(p, n as i32, start as i32) as i64 }
}

/// The number in the `n` trytes at `p` (1 to 4), big-endian, each read
/// with its sign, as the assembly server read what a client gave: trytes
/// that are not octets give what they gave there, which may be below 0
/// or past 2^32. A Rust u8 load is only for trytes known to be octets.
pub fn tgetn(p: *const u8, n: usize) -> i64 {
    let w = words();
    unsafe { ip_tgetn(p, n as i32, w) };
    word(w, 0)
}

/// Write `v` as `n` big-endian trytes at `p`, as the assembly server's
/// ip_putn did: octets when `v` fits them, and that server's trytes when
/// not.
pub fn tputn(p: *mut u8, v: i32, n: usize) {
    unsafe { ip_tputn(p, v, n as i32) }
}

/// The number in the `n` octets at `p`, 2 to 4, most significant first:
/// `bldn` or `bldnh` (`ip_ngetn`).
#[inline(always)]
pub fn getn(p: *const u8, n: usize) -> u32 {
    unsafe { ip_ngetn(p, n as i32) }
}

/// Write `v` as `n` octets at `p`, 2 to 4, most significant first: `bstn`
/// or `bstnh` (`ip_nputn`).
#[inline(always)]
pub fn putn(p: *mut u8, v: u32, n: usize) {
    unsafe { ip_nputn(p, v, n as i32) }
}

/// Copy `n` trytes from `from` to `to` (`ip_tcopy`): every move of a
/// connection's octets within the server goes through it.
pub fn copy(from: *const u8, to: *mut u8, n: usize) {
    unsafe { ip_tcopy(from, to, n as i32) }
}

/// Word `i` from the word-aligned address `p`.
#[inline(always)]
pub fn word(p: *const u8, i: usize) -> i64 {
    unsafe { lw(p.wrapping_add(3 * i)) }
}

/// The words buffer: its first word's address (a word's centre).
fn words() -> *mut u8 {
    (&raw const ip_words).cast_mut()
}

/// An address as a call's argument.
pub fn addr(p: *const u8) -> i64 {
    p as usize as i64
}
