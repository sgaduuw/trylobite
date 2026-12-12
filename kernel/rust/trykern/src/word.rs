//! Words: what the machine moves, 27 trits, and what Rust cannot name.
//! A word is an i64 on the Rust side (detrytus docs/rust.md, "Words and
//! the machine"), and the builtins below are single instructions.

/// A machine word's value, ±(3^27 − 1)/2 at most.
pub type Word = i64;

unsafe extern "C" {
    #[link_name = "detrytus.lw"]
    fn lw(p: *const u8) -> Word;
    #[link_name = "detrytus.lw32"]
    fn lw32(p: *const u8) -> i32;
    #[link_name = "detrytus.sw"]
    fn sw(p: *mut u8, w: Word);
    #[link_name = "detrytus.csrr"]
    fn csrr(csr: i32) -> Word;
}

use crate::layout::TIMEH_TICKS;

/// The wall clock, the `time` CSR (detrytus isa.md 8.2): its low word,
const CSR_TIME: i32 = -8747;
/// ... and its high word, `timeh`.
const CSR_TIMEH: i32 = -8744;

/// A fresh random word, the `entropy` CSR (detrytus platform.md, The
/// entropy source).
const CSR_ENTROPY: i32 = -2187;

/// The kernel address a word holds, as a pointer. Every kernel address
/// is within ±2^31 (include/layout.s, MEM_MAX), so the i32 keeps it.
pub fn addr(w: Word) -> *mut u8 {
    w as i32 as isize as *mut u8
}

/// `off` trytes on from `p`.
#[inline(always)]
pub fn offset(p: *const u8, off: Word) -> *mut u8 {
    p.wrapping_offset(off as isize).cast_mut()
}

/// The word at `p`, which must be aligned.
pub fn load(p: *const u8) -> Word {
    unsafe { lw(p) }
}

/// The word `off` trytes from `p`, which must fit an i32 (a state, a
/// small count): one instruction fewer than the four that split a word.
pub fn load_small_at(p: *const u8, off: Word) -> i32 {
    unsafe { lw32(offset(p, off)) }
}

/// Store `w` in the word at `p`, which must be aligned.
pub fn store(p: *mut u8, w: Word) {
    unsafe { sw(p, w) }
}

/// The word `off` trytes from `p`.
pub fn load_at(p: *const u8, off: Word) -> Word {
    load(offset(p, off))
}

/// Store `w` in the word `off` trytes from `p`.
pub fn store_at(p: *mut u8, off: Word, w: Word) {
    store(offset(p, off), w)
}

/// `now - then` for two low words of the clock, wrapped into a word
/// as the machine's `sub` wraps it: the length of time between them,
/// right across +H27 as long as it fits a word.
pub fn elapsed(now: Word, then: Word) -> Word {
    let d = now - then;
    if d > TIMEH_TICKS / 2 {
        d - TIMEH_TICKS
    } else if d < -(TIMEH_TICKS / 2) {
        d + TIMEH_TICKS
    } else {
        d
    }
}

/// A time on the clock, which counts in 54 trits (detrytus isa.md 8.2):
/// `high` x 3^27 + `low`, each a word. The fields are in that order so
/// that the derived comparison, the high words first and the low only
/// when they are equal, orders times as the counts: a balanced low word
/// takes each of the 3^27 values once.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub struct Time {
    pub high: Word,
    pub low: Word,
}

impl Time {
    /// The clock, its two words read so that they agree: the high word,
    /// the low, the high again, until it did not change.
    #[inline(always)]
    pub fn now() -> Time {
        loop {
            let high = unsafe { csrr(CSR_TIMEH) };
            let low = unsafe { csrr(CSR_TIME) };
            if unsafe { csrr(CSR_TIMEH) } == high {
                return Time { high, low };
            }
        }
    }

    /// `ticks` later, for 0 <= `ticks` < 3^27: the low word's wrap is
    /// carried into the high.
    #[inline(always)]
    pub fn plus(self, ticks: Word) -> Time {
        let low = self.low + ticks;
        if low > TIMEH_TICKS / 2 {
            Time { high: self.high + 1, low: low - TIMEH_TICKS }
        } else {
            Time { high: self.high, low }
        }
    }
}

/// The CSR numbered `n` (detrytus isa.md 8.2).
pub fn csr(n: i32) -> Word {
    unsafe { csrr(n) }
}

/// The trap this hart took last: its cause and its tval, ring 0's
/// `stcause` and `stval` (detrytus isa.md 8.2: CSRs 2190 and 2191, ring
/// 0, read/write, indices 3 and 4).
pub fn trap() -> (Word, Word) {
    (csr(2190), csr(2191))
}

/// A random word from the hardware, every value as likely as any other
/// (unless the machine runs with a fixed seed, `detrytus run --seed`).
pub fn entropy() -> Word {
    unsafe { csrr(CSR_ENTROPY) }
}
