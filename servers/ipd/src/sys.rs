//! The kernel's calls, in whole words through crates/trysys, as the file
//! server has them (servers/fsd/src/sys.rs), the clock, and the leaves of
//! servers/ipd/ipd.s, which frame.rs calls, checking what each touches.

use crate::layout::word::{ALARM_NOTICE, SYS_ALARM, SYS_BRK, SYS_COPYIN, SYS_COPYOUT};
use crate::layout::word::{SYS_FILL, SYS_RECEIVE, SYS_REPLY, SYS_RESERVE, SYS_WINDOW};
use crate::frame::Piece;
use trynum::{B32, Word};

pub use trysys::{call, exit, more};

// The leaves take one register an argument and give one back, so their
// counts are `usize` and their fields `B32`, each that register on
// detrytus' 32-bit target: rustc declares them as it did the `i32` and
// `u32` they were, and the translation is the same (#222's survey). A
// word crosses only through memory (ip_words).
unsafe extern "C" {
    /// The Internet checksum of `n` octets at `p`, starting from the sum
    /// `start` (servers/ipd/ip_sum.s).
    pub fn ip_sum(p: *const u8, n: usize, start: B32) -> B32;
    /// Copy `n` trytes from `from` to `to` as through a temporary, so the
    /// two may overlap either way (servers/ipd/ip_copy.s).
    pub fn ip_tcopy(from: *const u8, to: *mut u8, n: usize);
    /// The `n` trytes at `p`, each with its sign, as base 256: a word at
    /// `out` (servers/ipd/ipd.s).
    pub fn ip_tgetn(p: *const u8, n: usize, out: *mut u8);
    /// `v`, a signed 32-bit value held as its unsigned one, as `n` trytes
    /// at `p`, by rem and div by 256 (servers/ipd/ipd.s).
    pub fn ip_tputn(p: *mut u8, v: B32, n: usize);
    /// The number in the `n` octets at `p`, 2 to 4, most significant
    /// first (servers/ipd/ip_order.s).
    pub fn ip_ngetn(p: *const u8, n: usize) -> B32;
    /// `v` as `n` octets at `p`, 2 to 4, most significant first
    /// (servers/ipd/ip_order.s).
    pub fn ip_nputn(p: *mut u8, v: B32, n: usize);
    // ABI: detrytus docs/rust.md declares csrr and lw over `i32` and
    // `i64`. `Word` is `repr(transparent)` over its `i64`, so the IR is
    // the same, as the kernel's csrr is; a word read is in a word's range.
    #[link_name = "detrytus.csrr"]
    fn csrr(csr: i32) -> Word;
    #[link_name = "detrytus.lw"]
    pub fn lw(p: *const u8) -> Word;
    /// The word-aligned buffer (servers/ipd/ipd.s).
    pub static ip_words: u8;
}

/// A message receive gave: who sent it (FROM_KERNEL for a notice), its
/// operation (or the notice's NOTE_) and its words after that.
#[derive(Clone, Copy)]
pub struct Message {
    pub from: Word,
    pub op: Word,
    pub a: [Word; 3],
}

/// Wait for a call or a notice.
pub fn receive() -> Message {
    let from = call(SYS_RECEIVE, &[]);
    Message { from, op: more(0), a: [more(1), more(2), more(3)] }
}

/// Answer the call of `to` with four words: 0, E_NOPROC.
pub fn reply(to: Word, answer: [Word; 4]) -> Word {
    let [a, b, c, d] = answer;
    call(SYS_REPLY, &[to, a, b, c, d])
}

/// Copy the trytes of `to` from `from` in process `pid`, whose call is
/// held: 0, E_NOPROC, E_FAULT (an address the process does not have).
pub fn copyin(pid: Word, from: Word, to: Piece) -> Word {
    call(SYS_COPYIN, &[pid, from, to.addr(), word(to.len())])
}

/// Copy the trytes of `from` to `to` in process `pid`: as copyin.
pub fn copyout(pid: Word, from: Piece, to: Word) -> Word {
    call(SYS_COPYOUT, &[pid, from.addr(), to, word(from.len())])
}

/// Reserve a descriptor of process `pid`'s for a handle to come: the
/// descriptor, E_MFILE, E_NOPROC.
pub fn reserve(pid: Word) -> Word {
    call(SYS_RESERVE, &[pid])
}

/// Put handle `handle` in process `pid`'s descriptor `fd`, reserved
/// before: the descriptor, or why not.
pub fn fill(pid: Word, fd: Word, handle: usize) -> Word {
    call(SYS_FILL, &[pid, fd, word(handle)])
}

/// Make block window `k`: 0, E_INVAL, E_NOMEM.
pub fn window(k: Word) -> Word {
    call(SYS_WINDOW, &[k])
}

/// Make the heap reach `end` (BRK_QUERY only asks): the break, E_NOMEM.
pub fn brk(end: Word) -> Word {
    call(SYS_BRK, &[end])
}

/// A NOTE_ALARM notice when the clock reaches the time whose low and
/// high words are `low` and `high` (NO_ALARM, 0 cancels it): 0, E_INVAL.
pub fn alarm(low: Word, high: Word) -> Word {
    call(SYS_ALARM, &[low, high, ALARM_NOTICE])
}

/// The wall clock's low word, the `time` CSR (detrytus isa.md 8.2). The
/// CSR's number is the builtin's immediate, an ABI `i32` written where it
/// is passed.
#[inline(always)]
fn time_low() -> Word {
    // SAFETY: csrr reads a CSR into a register and touches no memory;
    // `time` is readable at ring +1.
    unsafe { csrr(-8747) }
}

/// ... and its high word, `timeh`.
#[inline(always)]
fn time_high() -> Word {
    // SAFETY: as time_low's.
    unsafe { csrr(-8744) }
}

/// The clock in ticks, its low and high words (TIMEH_TICKS), read high,
/// low, high until the high word held, so that the two agree.
pub fn now() -> (Word, Word) {
    loop {
        let high = time_high();
        let low = time_low();
        if time_high() == high {
            return (low, high);
        }
    }
}

/// The clock's low word alone, as the assembly server read it for a
/// round trip or a first sequence number.
pub fn time() -> Word {
    time_low()
}

/// The time `ticks` from now (0 <= ticks, a word), its low and high
/// words: a low word that passes the largest word wraps, as the machine's
/// add does, and carries into the high (the assembly server's ip_later).
/// With `ticks` not negative, the sum wrapped exactly when it came out
/// below the low word it started from.
pub fn later(ticks: Word) -> (Word, Word) {
    let (low, high) = now();
    let at = low.wrapping_add(ticks);
    if at < low { (at, high + Word::ONE) } else { (at, high) }
}

/// An address as a call's argument.
#[inline(always)]
pub fn addr(p: *const u8) -> Word {
    word(p as usize)
}

/// The word of a length, a count or an index. Any `usize` on detrytus
/// fits a word, so the 0 is never taken there (the build drops the
/// branch).
#[inline(always)]
pub fn word(n: usize) -> Word {
    Word::from_usize(n).unwrap_or(Word::ZERO)
}
