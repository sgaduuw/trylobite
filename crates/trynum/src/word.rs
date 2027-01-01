//! `Word`: the machine word, 27 trits.

use core::ops::{Add, Div, Mul, Neg, Rem, Sub};

use crate::Tryte;

/// ±(3^27 − 1)/2, the largest word.
const WORD_MAX: i64 = 3_812_798_742_493;
/// 3^27, the number of words.
const WORD_MOD: i64 = 7_625_597_484_987;
/// The trits of a word.
const TRITS: u32 = 27;

/// A machine word: a value in ±(3^27 − 1)/2 = ±3,812,798,742,493.
///
/// Its arithmetic gives what the machine's does. An overflow wraps into the
/// range, as the ISA's `wrap` does, in a release build, and aborts under
/// `debug_assertions`; the `wrapping_*` and `checked_*` methods are for
/// code that means one or the other. Division truncates, a remainder has
/// the dividend's sign, and a zero divisor aborts in every build.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Default)]
#[cfg_attr(any(test, feature = "debug"), derive(Debug))]
pub struct Word(i64);

#[inline]
const fn in_range(v: i64) -> bool {
    -WORD_MAX <= v && v <= WORD_MAX
}

/// `v` reduced into a word's balanced range, as the ISA's `wrap` does.
/// Reducing with `rem_euclid` first keeps every step inside an `i64`.
#[inline]
const fn wrap(v: i64) -> Word {
    let r = v.rem_euclid(WORD_MOD);
    Word(if r > WORD_MAX { r - WORD_MOD } else { r })
}

/// The same for a product, which can be past an `i64`.
#[inline]
fn wrap_wide(v: i128) -> Word {
    // Under WORD_MOD, so the cast cuts nothing.
    wrap((v % i128::from(WORD_MOD)) as i64)
}

/// Abort on a result out of range where a debug build checks for it.
#[inline]
fn checked_in_debug(fits: bool) {
    if cfg!(debug_assertions) && !fits {
        panic!("Word overflow");
    }
}

impl Word {
    /// The smallest word, −3,812,798,742,493.
    pub const MIN: Word = Word(-WORD_MAX);
    /// The largest word, 3,812,798,742,493.
    pub const MAX: Word = Word(WORD_MAX);
    pub const ZERO: Word = Word(0);
    pub const ONE: Word = Word(1);

    /// The word `v`, which must be in range: out of range, it is a
    /// compile error in a const and aborts at run time.
    ///
    /// ```
    /// const N: trynum::Word = trynum::Word::new(3_812_798_742_493);
    /// assert!(N == trynum::Word::MAX);
    /// ```
    ///
    /// ```compile_fail
    /// const N: trynum::Word = trynum::Word::new(3_812_798_742_494);
    /// assert!(N == trynum::Word::MAX);
    /// ```
    #[inline]
    pub const fn new(v: i64) -> Word {
        if !in_range(v) {
            panic!("Word out of range");
        }
        Word(v)
    }

    /// The word `v`, if it is in range.
    #[inline]
    pub const fn from_i64(v: i64) -> Option<Word> {
        if in_range(v) { Some(Word(v)) } else { None }
    }

    /// The word's value as an `i64`.
    #[inline]
    pub const fn to_i64(self) -> i64 {
        self.0
    }

    // Two words' sum or difference is well inside an i64, so it is exact
    // before it is wrapped or checked.
    #[inline]
    pub fn wrapping_add(self, o: Word) -> Word {
        wrap(self.0 + o.0)
    }

    #[inline]
    pub fn checked_add(self, o: Word) -> Option<Word> {
        Word::from_i64(self.0 + o.0)
    }

    #[inline]
    pub fn checked_sub(self, o: Word) -> Option<Word> {
        Word::from_i64(self.0 - o.0)
    }

    /// Shifted left by `n` trits, wrapping: `self × 3^n`, wrapped.
    /// 27 or more gives 0.
    #[inline]
    pub fn shl_trits(self, n: u32) -> Word {
        if n >= TRITS {
            return Word::ZERO;
        }
        wrap_wide(i128::from(self.0) * i128::from(3_i64.pow(n)))
    }

    /// Shifted right by `n` trits: the low `n` trits dropped, which is
    /// `self / 3^n` rounded to nearest (3^n is odd, so there are no ties).
    /// 27 or more gives 0.
    #[inline]
    pub fn shr_trits(self, n: u32) -> Word {
        if n >= TRITS {
            return Word::ZERO;
        }
        let d = 3_i64.pow(n);
        Word((self.0 + (d - 1) / 2).div_euclid(d))
    }

    /// The word as a `usize`, if it is 0 or more and fits detrytus's
    /// 32-bit `usize`. The host's `usize` is wider, but both stop at
    /// `u32::MAX`.
    #[inline]
    pub fn to_usize(self) -> Option<usize> {
        self.to_u32().and_then(|v| usize::try_from(v).ok())
    }

    #[inline]
    pub fn to_u32(self) -> Option<u32> {
        u32::try_from(self.0).ok()
    }

    /// The word for an index or a length, if it fits a word.
    #[inline]
    pub fn from_usize(v: usize) -> Option<Word> {
        i64::try_from(v).ok().and_then(Word::from_i64)
    }

    /// The word in decimal, as `{}` writes an `i64`: a `-` first when it
    /// is negative, then its digits, given to `out` in one call. For
    /// messages that would otherwise carry `core::fmt` for one number.
    pub fn write_decimal<W: FnMut(&[u8])>(self, out: &mut W) {
        let ten = Word::new(10);
        let mut buf = [0u8; 14]; // a sign and WORD_MAX's 13 digits
        let mut at = buf.len();
        // The range is symmetric: the magnitude is a word too.
        let mut v = if self < Word::ZERO { -self } else { self };
        loop {
            at -= 1;
            buf[at] = b'0' + (v % ten).0 as u8; // 0 to 9
            v = v / ten;
            if v == Word::ZERO {
                break;
            }
        }
        if self < Word::ZERO {
            at -= 1;
            buf[at] = b'-';
        }
        out(&buf[at..]);
    }
}

impl Add for Word {
    type Output = Word;
    #[inline]
    fn add(self, o: Word) -> Word {
        checked_in_debug(in_range(self.0 + o.0));
        self.wrapping_add(o)
    }
}

impl Sub for Word {
    type Output = Word;
    #[inline]
    fn sub(self, o: Word) -> Word {
        checked_in_debug(in_range(self.0 - o.0));
        wrap(self.0 - o.0)
    }
}

impl Mul for Word {
    type Output = Word;
    #[inline]
    fn mul(self, o: Word) -> Word {
        let p = i128::from(self.0) * i128::from(o.0);
        checked_in_debug(i128::from(-WORD_MAX) <= p && p <= i128::from(WORD_MAX));
        wrap_wide(p)
    }
}

/// The range is symmetric, so a quotient never overflows: `MIN / −1` is
/// `MAX`.
impl Div for Word {
    type Output = Word;
    #[inline]
    fn div(self, o: Word) -> Word {
        Word(self.0 / o.0)
    }
}

impl Rem for Word {
    type Output = Word;
    #[inline]
    fn rem(self, o: Word) -> Word {
        Word(self.0 % o.0)
    }
}

/// Negation flips every trit, so it never overflows.
impl Neg for Word {
    type Output = Word;
    #[inline]
    fn neg(self) -> Word {
        Word(-self.0)
    }
}

impl From<Tryte> for Word {
    #[inline]
    fn from(t: Tryte) -> Word {
        Word(i64::from(t.to_i32()))
    }
}

#[cfg(test)]
mod tests {
    extern crate std;

    use super::*;

    #[test]
    #[should_panic(expected = "Word out of range")]
    fn new_out_of_range_aborts() {
        let _ = Word::new(WORD_MAX + 1);
    }

    #[test]
    #[should_panic(expected = "attempt to divide by zero")]
    fn division_by_zero_aborts() {
        let _ = Word::new(7) / Word::ZERO;
    }

    #[test]
    #[should_panic(expected = "divisor of zero")]
    fn remainder_by_zero_aborts() {
        let _ = Word::new(7) % Word::ZERO;
    }

    // Expected values below come from an independent balanced-ternary
    // model (trit digit lists in Python), not from this code.

    #[test]
    fn right_shift_rounds_to_nearest() {
        let cases = [(13, 4), (14, 5), (-13, -4), (-14, -5), (2, 1), (-2, -1)];
        for (v, r) in cases {
            assert_eq!(Word::new(v).shr_trits(1), Word::new(r));
        }
        assert_eq!(Word::MAX.shr_trits(5), Word::new(15_690_529_804));
        assert_eq!(Word::new(-1_234_567).shr_trits(5), Word::new(-5_081));
    }

    #[test]
    fn left_shift_wraps() {
        assert_eq!(Word::MAX.shl_trits(1), Word::new(WORD_MAX - 1));
        assert_eq!(
            Word::new(123_456_789).shl_trits(10),
            Word::new(-335_597_551_326)
        );
        assert_eq!(Word::MAX.shl_trits(26), Word::new(2_541_865_828_329));
    }

    #[test]
    fn usize_conversions_answer_as_detrytus() {
        assert_eq!(Word::new(4_294_967_295).to_usize(), Some(4_294_967_295));
        assert_eq!(Word::new(4_294_967_296).to_usize(), None);
        assert_eq!(Word::new(-1).to_usize(), None);
        assert_eq!(Word::from_usize(1 << 40), Some(Word::new(1 << 40)));
        assert_eq!(Word::from_usize(usize::MAX), None);
    }

    /// What `{}` writes for the same `i64`, at the edges and over a
    /// seeded spread of the range.
    #[test]
    fn decimal_is_what_format_writes() {
        let check = |v: i64| {
            let mut got = std::vec::Vec::new();
            Word::new(v).write_decimal(&mut |b: &[u8]| got.extend_from_slice(b));
            assert_eq!(std::str::from_utf8(&got), Ok(std::format!("{v}").as_str()));
        };
        for v in [0, 1, -1, 9, -9, 10, -10, WORD_MAX, -WORD_MAX] {
            check(v);
        }
        let mut seed: u64 = 220;
        for _ in 0..10_000 {
            seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
            let v = i64::try_from(seed >> 21).unwrap() % (2 * WORD_MAX + 1) - WORD_MAX;
            check(v);
        }
    }
}
