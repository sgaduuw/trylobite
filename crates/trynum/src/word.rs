//! `Word`: the machine word, 27 trits.

use core::cmp::Ordering;
use core::ops::{Add, Div, Mul, Neg, Rem, Sub};

use crate::sys::{self, WORD_MAX};
use crate::{Trit, Tryte};

/// A machine word: a value in ±(3^27 − 1)/2 = ±3,812,798,742,493.
///
/// Its arithmetic is the machine's: on detrytus each operation is one
/// builtin instruction on the word. A word crosses a function boundary
/// as two binary limbs, joined on the way in and split on the way out,
/// so the methods are `#[inline]` and a chain of them in one function
/// fuses, one split at its end. An overflow wraps into the range, as
/// the ISA's `wrap` does, in a release build, and aborts under
/// `debug_assertions`; the `wrapping_*` and `checked_*` methods are for
/// code that means one or the other. Division by zero aborts in every
/// build.
///
/// The `i64` inside is the word's value and nothing else. It is reached
/// only through [`Word::to_i64`] and [`Word::from_i64`], at the ABI.
#[repr(transparent)]
#[derive(Clone, Copy, PartialEq, Eq, Hash, Default)]
#[cfg_attr(any(test, feature = "debug"), derive(Debug))]
pub struct Word(i64);

/// Abort on an overflow that a debug build checks for.
#[inline]
const fn overflowed(w: Option<Word>) -> Word {
    match w {
        Some(w) => w,
        None => panic!("Word overflow"),
    }
}

#[inline]
const fn in_range(v: i64) -> bool {
    -WORD_MAX <= v && v <= WORD_MAX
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

    /// `v` wrapped into a word's range, as the machine wraps it.
    ///
    /// There is no wrap builtin, so this is the plain `i64` path on
    /// detrytus too: a 64-bit remainder done in limbs, with the
    /// translator's helper calls (about 256 instructions). An ABI value
    /// known to be in range should use [`Word::new`] or
    /// [`Word::from_i64`] instead.
    #[inline]
    pub const fn wrapping_new(v: i64) -> Word {
        Word(sys::wrap(v))
    }

    /// The word `v`, if it is in range. The boundary to ABI code only
    /// (a word loaded with `lw`, a system call's result): elsewhere a
    /// value is a `Word` from the start.
    #[inline]
    pub const fn from_i64(v: i64) -> Option<Word> {
        if in_range(v) { Some(Word(v)) } else { None }
    }

    /// The word `v`, unchecked. A file server's hot path only, where a
    /// check on every load costs more than the page it fits in.
    ///
    /// # Safety
    ///
    /// SAFETY: the caller guarantees `v` is in a word's range, as a
    /// value just loaded with `lw` is. Debug builds assert it.
    #[inline(always)]
    pub const unsafe fn from_i64_unchecked(v: i64) -> Word {
        debug_assert!(in_range(v), "Word out of range");
        Word(v)
    }

    /// The word's value as an `i64`. The boundary to ABI code only (a
    /// word stored with `sw`, a system call's argument).
    #[inline]
    pub const fn to_i64(self) -> i64 {
        self.0
    }

    #[inline]
    pub fn wrapping_add(self, o: Word) -> Word {
        Word(sys::wadd(self.0, o.0))
    }

    #[inline]
    pub fn wrapping_sub(self, o: Word) -> Word {
        Word(sys::wsub(self.0, o.0))
    }

    #[inline]
    pub fn wrapping_mul(self, o: Word) -> Word {
        Word(sys::wmul(self.0, o.0))
    }

    /// The machine's `div`: truncating, and 0 for a zero divisor.
    #[inline]
    pub fn wrapping_div(self, o: Word) -> Word {
        Word(sys::wdiv(self.0, o.0))
    }

    /// The machine's `rem`: the dividend's sign, and the dividend itself
    /// for a zero divisor.
    #[inline]
    pub fn wrapping_rem(self, o: Word) -> Word {
        Word(sys::wrem(self.0, o.0))
    }

    // The checks use the wrapped result and comparisons, not a wider
    // sum, so that on detrytus they stay single instructions: adding a
    // positive word that wraps lands below where it started, and the
    // reverse for a negative one.
    #[inline]
    pub fn checked_add(self, o: Word) -> Option<Word> {
        let r = self.wrapping_add(o);
        if (o > Word::ZERO && r < self) || (o < Word::ZERO && r > self) {
            None
        } else {
            Some(r)
        }
    }

    #[inline]
    pub fn checked_sub(self, o: Word) -> Option<Word> {
        let r = self.wrapping_sub(o);
        if (o > Word::ZERO && r > self) || (o < Word::ZERO && r < self) {
            None
        } else {
            Some(r)
        }
    }

    /// The low word of the product is the product exactly when the high
    /// word is zero.
    #[inline]
    pub fn checked_mul(self, o: Word) -> Option<Word> {
        let (lo, hi) = self.mul_wide(o);
        if hi == Word::ZERO { Some(lo) } else { None }
    }

    /// `None` for a zero divisor. The range is symmetric, so a quotient
    /// never overflows: `MIN / −1` is `MAX`.
    #[inline]
    pub fn checked_div(self, o: Word) -> Option<Word> {
        if o == Word::ZERO {
            None
        } else {
            Some(self.wrapping_div(o))
        }
    }

    /// The 54-trit product as its low and high words (`mul`, `mulh`):
    /// `hi × 3^27 + lo` is exact.
    #[inline]
    pub fn mul_wide(self, o: Word) -> (Word, Word) {
        (Word(sys::wmul(self.0, o.0)), Word(sys::wmulh(self.0, o.0)))
    }

    /// Trit by trit, the lesser of each pair (Kleene AND).
    #[inline]
    pub fn tmin(self, o: Word) -> Word {
        Word(sys::tmin(self.0, o.0))
    }

    /// Trit by trit, the greater of each pair (Kleene OR).
    #[inline]
    pub fn tmax(self, o: Word) -> Word {
        Word(sys::tmax(self.0, o.0))
    }

    /// Shifted left by `n` trits, wrapping: `self × 3^n`, wrapped.
    /// 27 or more gives 0.
    #[inline]
    pub fn shl_trits(self, n: u32) -> Word {
        Word(sys::wsh(self.0, shift_count(n)))
    }

    /// Shifted right by `n` trits: the low `n` trits dropped, which is
    /// `self / 3^n` rounded to nearest. 27 or more gives 0.
    #[inline]
    pub fn shr_trits(self, n: u32) -> Word {
        Word(sys::wsh(self.0, -shift_count(n)))
    }

    /// The word as a `usize`, if it is 0 or more and fits detrytus's
    /// 32-bit `usize`. The host's `usize` is wider, but a host test
    /// answers as detrytus would, so both stop at `u32::MAX`.
    #[inline]
    pub fn to_usize(self) -> Option<usize> {
        self.to_u32().and_then(|v| usize::try_from(v).ok())
    }

    /// The word as an octet, if it is 0 to 255.
    #[inline]
    pub fn to_u8(self) -> Option<u8> {
        u8::try_from(self.0).ok()
    }

    #[inline]
    pub fn to_u32(self) -> Option<u32> {
        u32::try_from(self.0).ok()
    }

    #[inline]
    pub fn to_i32(self) -> Option<i32> {
        i32::try_from(self.0).ok()
    }

    /// The word for an index or a length, if it fits a word (any
    /// `usize` does on detrytus).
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
            buf[at] = b'0' + (v % ten).to_u8().unwrap_or(0); // always 0 to 9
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

/// A count past 27 shifts everything out, as 27 does, and keeps the
/// count inside the builtin's `i32`.
#[inline]
fn shift_count(n: u32) -> i32 {
    match i32::try_from(n) {
        Ok(n) if n < 27 => n,
        _ => 27,
    }
}

impl Add for Word {
    type Output = Word;
    #[inline]
    fn add(self, o: Word) -> Word {
        if cfg!(debug_assertions) {
            overflowed(self.checked_add(o))
        } else {
            self.wrapping_add(o)
        }
    }
}

impl Sub for Word {
    type Output = Word;
    #[inline]
    fn sub(self, o: Word) -> Word {
        if cfg!(debug_assertions) {
            overflowed(self.checked_sub(o))
        } else {
            self.wrapping_sub(o)
        }
    }
}

impl Mul for Word {
    type Output = Word;
    #[inline]
    fn mul(self, o: Word) -> Word {
        if cfg!(debug_assertions) {
            overflowed(self.checked_mul(o))
        } else {
            self.wrapping_mul(o)
        }
    }
}

/// Ruling 4: a zero divisor aborts in every build, rather than give the
/// machine's silent 0.
impl Div for Word {
    type Output = Word;
    #[inline]
    fn div(self, o: Word) -> Word {
        match self.checked_div(o) {
            Some(q) => q,
            None => panic!("Word division by zero"),
        }
    }
}

impl Rem for Word {
    type Output = Word;
    #[inline]
    fn rem(self, o: Word) -> Word {
        if o == Word::ZERO {
            panic!("Word division by zero");
        }
        self.wrapping_rem(o)
    }
}

/// Negation flips every trit, so it never overflows.
impl Neg for Word {
    type Output = Word;
    #[inline]
    fn neg(self) -> Word {
        Word(sys::wsub(0, self.0))
    }
}

/// Ruling 5: the order is `wcmp`'s on detrytus.
impl Ord for Word {
    #[inline(always)]
    fn cmp(&self, o: &Word) -> Ordering {
        sys::wcmp(self.0, o.0).cmp(&0)
    }
    #[inline]
    fn max(self, o: Word) -> Word {
        Word(sys::wmax(self.0, o.0))
    }
    #[inline]
    fn min(self, o: Word) -> Word {
        Word(sys::wmin(self.0, o.0))
    }
}

impl PartialOrd for Word {
    #[inline(always)]
    fn partial_cmp(&self, o: &Word) -> Option<Ordering> {
        Some(self.cmp(o))
    }
    #[inline(always)]
    fn lt(&self, o: &Word) -> bool {
        sys::wcmp(self.0, o.0) < 0
    }
    #[inline(always)]
    fn le(&self, o: &Word) -> bool {
        sys::wcmp(self.0, o.0) <= 0
    }
    #[inline(always)]
    fn gt(&self, o: &Word) -> bool {
        sys::wcmp(self.0, o.0) > 0
    }
    #[inline(always)]
    fn ge(&self, o: &Word) -> bool {
        sys::wcmp(self.0, o.0) >= 0
    }
}

impl From<u8> for Word {
    #[inline]
    fn from(v: u8) -> Word {
        Word(i64::from(v))
    }
}

impl From<Tryte> for Word {
    #[inline]
    fn from(t: Tryte) -> Word {
        Word(i64::from(t.to_i32()))
    }
}

impl From<Trit> for Word {
    #[inline]
    fn from(t: Trit) -> Word {
        Word(i64::from(t.to_i8()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const WORD_MAX: i64 = 3_812_798_742_493;

    #[test]
    fn word_wraps_at_its_edges() {
        assert_eq!(Word::MAX.wrapping_add(Word::ONE), Word::MIN);
        assert_eq!(Word::MIN.wrapping_sub(Word::ONE), Word::MAX);
        assert_eq!(Word::MAX.to_i64(), WORD_MAX);
    }

    #[test]
    #[should_panic(expected = "Word overflow")]
    #[cfg(debug_assertions)]
    fn word_overflow_aborts_in_tests() {
        let _ = Word::MAX + Word::ONE;
    }

    #[test]
    #[should_panic(expected = "Word out of range")]
    #[cfg(debug_assertions)]
    fn an_unchecked_word_out_of_range_aborts_in_tests() {
        // SAFETY: none; the value is out of range on purpose.
        let _ = unsafe { Word::from_i64_unchecked(WORD_MAX + 1) };
    }

    #[test]
    fn checked_ops_say_none_on_overflow() {
        assert_eq!(Word::MAX.checked_add(Word::ONE), None);
        assert_eq!(Word::new(7).checked_div(Word::ZERO), None);
    }

    #[test]
    #[should_panic(expected = "Word division by zero")]
    fn division_by_zero_aborts() {
        let _ = Word::new(7) / Word::ZERO;
    }

    #[test]
    fn wrapping_division_is_the_machines() {
        assert_eq!(Word::new(5).wrapping_div(Word::ZERO), Word::ZERO);
        assert_eq!(Word::new(5).wrapping_rem(Word::ZERO), Word::new(5));
        assert_eq!(Word::new(-7) / Word::new(2), Word::new(-3));
        assert_eq!(Word::new(-7) % Word::new(2), Word::new(-1));
    }

    #[test]
    fn checked_narrowing_never_truncates() {
        assert_eq!(Word::new(1 << 40).to_u32(), None);
        assert_eq!(Word::new(-1).to_usize(), None);
        assert_eq!(Word::new(1 << 40).to_i32(), None);
        assert_eq!(Word::new(4_000_000_000).to_u32(), Some(4_000_000_000));
    }

    #[test]
    fn construction_out_of_range() {
        assert_eq!(Word::from_i64(WORD_MAX + 1), None);
        assert_eq!(Word::wrapping_new(WORD_MAX + 1), Word::MIN);
    }

    #[test]
    #[should_panic(expected = "Word out of range")]
    fn new_out_of_range_aborts() {
        let _ = Word::new(WORD_MAX + 1);
    }

    #[test]
    fn mul_wide_rebuilds_the_product() {
        let (lo, hi) = Word::MAX.mul_wide(Word::MAX);
        assert_eq!(
            hi.to_i64() as i128 * 3i128.pow(27) + lo.to_i64() as i128,
            (WORD_MAX as i128).pow(2)
        );
    }

    #[test]
    fn trit_wise_min_max() {
        assert_eq!(Word::new(13).tmin(Word::new(-13)), Word::new(-13));
        assert_eq!(Word::new(13).tmax(Word::new(-13)), Word::new(13));
    }

    #[test]
    fn trit_shifts() {
        assert_eq!(Word::ONE.shl_trits(3), Word::new(27));
        assert_eq!(Word::new(27).shr_trits(3), Word::ONE);
    }

    // Expected values below come from an independent balanced-ternary
    // model (trit digit lists in Python), not from this code.

    #[test]
    #[cfg(not(debug_assertions))]
    fn word_overflow_wraps_in_release() {
        assert_eq!(Word::MAX + Word::ONE, Word::MIN);
        assert_eq!(Word::MIN - Word::ONE, Word::MAX);
        assert_eq!(
            Word::MAX * Word::new(2),
            Word::new(-2).wrapping_mul(Word::MIN)
        );
    }

    #[test]
    #[should_panic(expected = "Word overflow")]
    #[cfg(debug_assertions)]
    fn word_product_overflow_aborts_in_tests() {
        let _ = Word::MAX * Word::new(2);
    }

    #[test]
    #[should_panic(expected = "Word division by zero")]
    fn remainder_by_zero_aborts() {
        let _ = Word::new(7) % Word::ZERO;
    }

    #[test]
    fn checked_ops_at_both_edges() {
        assert_eq!(Word::MIN.checked_add(Word::new(-1)), None);
        assert_eq!(Word::MIN.checked_sub(Word::ONE), None);
        assert_eq!(Word::MAX.checked_sub(Word::new(-1)), None);
        assert_eq!(Word::MAX.checked_mul(Word::new(2)), None);
        assert_eq!(Word::MAX.checked_add(Word::MIN), Some(Word::ZERO));
        assert_eq!(Word::MAX.checked_sub(Word::MAX), Some(Word::ZERO));
        assert_eq!(
            Word::new(-3).checked_mul(Word::new(4)),
            Some(Word::new(-12))
        );
        assert_eq!(Word::MIN.checked_div(Word::new(-1)), Some(Word::MAX));
        assert_eq!(-Word::MIN, Word::MAX);
    }

    #[test]
    fn mul_wide_with_signs() {
        assert_eq!(
            Word::MIN.mul_wide(Word::MAX),
            (Word::new(-1_906_399_371_247), Word::new(-1_906_399_371_246))
        );
        assert_eq!(
            Word::new(-2).mul_wide(Word::MAX),
            (Word::ONE, Word::new(-1))
        );
        assert_eq!(Word::new(-2).wrapping_mul(Word::MAX), Word::ONE);
    }

    #[test]
    fn trit_wise_min_max_mixed() {
        assert_eq!(Word::new(8).tmin(Word::new(-6)), Word::new(-10));
        assert_eq!(Word::new(8).tmax(Word::new(-6)), Word::new(12));
        let (a, b) = (Word::new(123_456_789_012), Word::new(-987_654_321));
        assert_eq!(a.tmin(b), Word::new(-4_780_575_315));
        assert_eq!(a.tmax(b), Word::new(127_249_710_006));
    }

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
    fn left_shift_wraps_and_long_shifts_clear() {
        assert_eq!(Word::MAX.shl_trits(1), Word::new(WORD_MAX - 1));
        assert_eq!(
            Word::new(123_456_789).shl_trits(10),
            Word::new(-335_597_551_326)
        );
        assert_eq!(Word::MAX.shl_trits(26), Word::new(2_541_865_828_329));
        assert_eq!(Word::MAX.shl_trits(27), Word::ZERO);
        assert_eq!(Word::MAX.shr_trits(27), Word::ZERO);
        assert_eq!(Word::MIN.shl_trits(u32::MAX), Word::ZERO);
        assert_eq!(Word::MIN.shr_trits(u32::MAX), Word::ZERO);
    }

    #[test]
    fn order_and_extremes() {
        assert!(Word::MIN < Word::new(-1));
        assert!(Word::new(-1) < Word::ZERO);
        assert!(Word::MAX > Word::new(WORD_MAX - 1));
        assert_eq!(Word::MIN.max(Word::MAX), Word::MAX);
        assert_eq!(Word::MIN.min(Word::MAX), Word::MIN);
        assert_eq!(Word::new(5).cmp(&Word::new(5)), Ordering::Equal);
    }

    #[test]
    fn usize_conversions_answer_as_detrytus() {
        assert_eq!(Word::new(4_294_967_295).to_usize(), Some(4_294_967_295));
        assert_eq!(Word::new(4_294_967_296).to_usize(), None);
        assert_eq!(Word::new(-2_147_483_648).to_i32(), Some(i32::MIN));
        assert_eq!(Word::new(-2_147_483_649).to_i32(), None);
        assert_eq!(Word::new(-1).to_u32(), None);
        assert_eq!(Word::from_usize(1 << 40), Some(Word::new(1 << 40)));
        assert_eq!(Word::from_usize(usize::MAX), None);
    }

    #[test]
    fn octets_narrow_checked() {
        assert_eq!(Word::new(255).to_u8(), Some(255));
        assert_eq!(Word::new(256).to_u8(), None);
        assert_eq!(Word::new(-1).to_u8(), None);
        assert_eq!(Word::from(Word::new(200).to_u8().unwrap()), Word::new(200));
    }

    #[test]
    fn widening_is_free() {
        assert_eq!(Word::from(255u8), Word::new(255));
        assert_eq!(Word::from(crate::Trit::NEG), Word::new(-1));
        assert_eq!(Word::from(crate::Tryte::MIN), Word::new(-9_841));
        assert_eq!(Word::from_i64(-WORD_MAX), Some(Word::MIN));
        assert_eq!(Word::wrapping_new(i64::MIN), Word::new(1_637_966_580_328));
    }

    /// What `{}` writes for the same `i64`, at the edges and over a
    /// seeded spread of the range.
    #[test]
    fn decimal_is_what_format_writes() {
        extern crate std;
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
