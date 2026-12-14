//! `DWord`: two words, 54 trits.

use core::ops::{Add, AddAssign, Div, Mul, Neg, Rem, Sub, SubAssign};

use crate::sys::{WORD_MAX, WORD_MOD};
use crate::{Trit, Tryte, Word};

/// ±(3^54 − 1)/2, the largest double word.
const DWORD_MAX: i128 = 29_074_868_501_520_029_845_195_084;
/// 3^54, the number of double words.
const DWORD_MOD: i128 = 58_149_737_003_040_059_690_390_169;

/// A double word: a value in ±(3^54 − 1)/2, for values known to run past
/// a word but not binary by nature (the 54-trit clock, byte and step
/// counters).
///
/// Its arithmetic follows `Word`'s rules: an overflow wraps in a release
/// build and aborts under `debug_assertions`, and division by zero aborts
/// in every build. An `i128` inside (ruling 2): simple and exact, though
/// slow on detrytus, where the translator carries it as four limbs.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Default)]
#[cfg_attr(any(test, feature = "debug"), derive(Debug))]
pub struct DWord(i128);

#[inline]
const fn in_range(v: i128) -> bool {
    -DWORD_MAX <= v && v <= DWORD_MAX
}

/// `v` reduced into a double word's balanced range.
const fn wrap(v: i128) -> i128 {
    let r = v.rem_euclid(DWORD_MOD);
    if r > DWORD_MAX { r - DWORD_MOD } else { r }
}

/// `v` split as `hi × 3^27 + lo`, `lo` a balanced word.
fn split(v: i128) -> (i128, i128) {
    let m = i128::from(WORD_MOD);
    let r = v.rem_euclid(m);
    let lo = if r > i128::from(WORD_MAX) { r - m } else { r };
    ((v - lo) / m, lo)
}

/// Abort on an overflow that a debug build checks for.
#[inline]
const fn overflowed(d: Option<DWord>) -> DWord {
    match d {
        Some(d) => d,
        None => panic!("DWord overflow"),
    }
}

#[inline]
fn exact(v: Option<i128>) -> Option<DWord> {
    match v {
        Some(v) if in_range(v) => Some(DWord(v)),
        _ => None,
    }
}

impl DWord {
    pub const MIN: DWord = DWord(-DWORD_MAX);
    pub const MAX: DWord = DWord(DWORD_MAX);
    pub const ZERO: DWord = DWord(0);
    pub const ONE: DWord = DWord(1);

    /// The double word `v`, which must be in range: out of range, it is
    /// a compile error in a const and aborts at run time.
    #[inline]
    pub const fn new(v: i128) -> DWord {
        if !in_range(v) {
            panic!("DWord out of range");
        }
        DWord(v)
    }

    /// `v` wrapped into a double word's range.
    #[inline]
    pub const fn wrapping_new(v: i128) -> DWord {
        DWord(wrap(v))
    }

    /// The word this holds, if it is in a word's range.
    #[inline]
    pub fn to_word(self) -> Option<Word> {
        i64::try_from(self.0).ok().and_then(Word::from_i64)
    }

    // A sum or difference of two double words is within ±6 × 10^25,
    // well inside an i128, so it is exact before it is wrapped.
    #[inline]
    pub fn wrapping_add(self, o: DWord) -> DWord {
        DWord(wrap(self.0 + o.0))
    }

    #[inline]
    pub fn wrapping_sub(self, o: DWord) -> DWord {
        DWord(wrap(self.0 - o.0))
    }

    /// A product of two double words reaches 8 × 10^50, past an i128, so
    /// it is reduced by halves: with `a = ah × 3^27 + al` and `b` alike,
    /// `a × b ≡ al × bl + (ah × bl + al × bh) × 3^27` modulo 3^54, and
    /// each piece fits an i128 once the middle sum is reduced to a word.
    pub fn wrapping_mul(self, o: DWord) -> DWord {
        let (ah, al) = split(self.0);
        let (bh, bl) = split(o.0);
        let (_, mid) = split(ah * bl + al * bh);
        DWord(wrap(al * bl + mid * i128::from(WORD_MOD)))
    }

    #[inline]
    pub fn checked_add(self, o: DWord) -> Option<DWord> {
        exact(Some(self.0 + o.0))
    }

    #[inline]
    pub fn checked_sub(self, o: DWord) -> Option<DWord> {
        exact(Some(self.0 - o.0))
    }

    /// A product past an i128 is far past the range, so `None` there.
    #[inline]
    pub fn checked_mul(self, o: DWord) -> Option<DWord> {
        exact(self.0.checked_mul(o.0))
    }

    /// The two words of the double word's trits, high and low: `hi × 3^27
    /// + lo`, each a word, as the machine holds a double word.
    fn halves(self) -> (Word, Word) {
        let (hi, lo) = split(self.0);
        // |self| <= DWORD_MAX = WORD_MAX × 3^27 + WORD_MAX, so hi is a word.
        (Word::wrapping_new(hi as i64), Word::wrapping_new(lo as i64))
    }

    fn join(hi: Word, lo: Word) -> DWord {
        DWord(i128::from(hi.to_i64()) * i128::from(WORD_MOD) + i128::from(lo.to_i64()))
    }

    /// Trit by trit, the lesser of each pair (Kleene AND), a half at a
    /// time with `Word::tmin`.
    pub fn tmin(self, o: DWord) -> DWord {
        let ((ah, al), (bh, bl)) = (self.halves(), o.halves());
        DWord::join(ah.tmin(bh), al.tmin(bl))
    }

    /// Trit by trit, the greater of each pair (Kleene OR).
    pub fn tmax(self, o: DWord) -> DWord {
        let ((ah, al), (bh, bl)) = (self.halves(), o.halves());
        DWord::join(ah.tmax(bh), al.tmax(bl))
    }

    /// Shifted left by `n` trits, wrapping: `self × 3^n`, wrapped.
    /// 54 or more gives 0.
    pub fn shl_trits(self, n: u32) -> DWord {
        if n >= 54 {
            return DWord::ZERO;
        }
        self.wrapping_mul(DWord(3i128.pow(n)))
    }

    /// Shifted right by `n` trits: the low `n` trits dropped, which is
    /// `self / 3^n` rounded to nearest. 54 or more gives 0.
    pub fn shr_trits(self, n: u32) -> DWord {
        if n >= 54 {
            return DWord::ZERO;
        }
        let m = 3i128.pow(n);
        // The low n trits as a balanced number: m is odd, so no tie.
        let r = self.0.rem_euclid(m);
        let low = if r > m / 2 { r - m } else { r };
        DWord((self.0 - low) / m)
    }

    /// The double word in decimal, as `{}` writes an `i128`: a `-` first
    /// when it is negative, then its digits, given to `out` in one call,
    /// as `Word::write_decimal` does.
    pub fn write_decimal<W: FnMut(&[u8])>(self, out: &mut W) {
        let mut buf = [0u8; 27]; // a sign and DWORD_MAX's 26 digits
        let mut at = buf.len();
        // The range is symmetric: the magnitude is a double word too.
        let mut v = self.0.abs();
        loop {
            at -= 1;
            buf[at] = b'0' + (v % 10) as u8; // always 0 to 9
            v /= 10;
            if v == 0 {
                break;
            }
        }
        if self.0 < 0 {
            at -= 1;
            buf[at] = b'-';
        }
        out(&buf[at..]);
    }
}

impl Add for DWord {
    type Output = DWord;
    #[inline]
    fn add(self, o: DWord) -> DWord {
        if cfg!(debug_assertions) {
            overflowed(self.checked_add(o))
        } else {
            self.wrapping_add(o)
        }
    }
}

impl Sub for DWord {
    type Output = DWord;
    #[inline]
    fn sub(self, o: DWord) -> DWord {
        if cfg!(debug_assertions) {
            overflowed(self.checked_sub(o))
        } else {
            self.wrapping_sub(o)
        }
    }
}

impl AddAssign for DWord {
    #[inline]
    fn add_assign(&mut self, o: DWord) {
        *self = *self + o;
    }
}

impl SubAssign for DWord {
    #[inline]
    fn sub_assign(&mut self, o: DWord) {
        *self = *self - o;
    }
}

impl Mul for DWord {
    type Output = DWord;
    #[inline]
    fn mul(self, o: DWord) -> DWord {
        if cfg!(debug_assertions) {
            overflowed(self.checked_mul(o))
        } else {
            self.wrapping_mul(o)
        }
    }
}

/// Truncating, as `Word`'s; a zero divisor aborts in every build. The
/// range is symmetric, so a quotient never overflows.
impl Div for DWord {
    type Output = DWord;
    #[inline]
    fn div(self, o: DWord) -> DWord {
        if o.0 == 0 {
            panic!("DWord division by zero");
        }
        DWord(self.0 / o.0)
    }
}

/// The dividend's sign, as `Word`'s; a zero divisor aborts.
impl Rem for DWord {
    type Output = DWord;
    #[inline]
    fn rem(self, o: DWord) -> DWord {
        if o.0 == 0 {
            panic!("DWord division by zero");
        }
        DWord(self.0 % o.0)
    }
}

impl Neg for DWord {
    type Output = DWord;
    #[inline]
    fn neg(self) -> DWord {
        DWord(-self.0)
    }
}

impl From<Word> for DWord {
    #[inline]
    fn from(w: Word) -> DWord {
        DWord(i128::from(w.to_i64()))
    }
}

impl From<Tryte> for DWord {
    #[inline]
    fn from(t: Tryte) -> DWord {
        DWord(i128::from(t.to_i32()))
    }
}

impl From<Trit> for DWord {
    #[inline]
    fn from(t: Trit) -> DWord {
        DWord(i128::from(t.to_i8()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Word;

    #[test]
    fn dword_holds_every_u64() {
        let v = DWord::from(Word::MAX) * DWord::from(Word::MAX);
        assert!(v.to_word().is_none());
    }

    // Expected values from an independent trit-digit model in Python.

    #[test]
    fn dword_trit_logic_goes_trit_by_trit() {
        let a = DWord::new(12_345_678_901_234_567_890_123);
        let b = DWord::new(-9_876_543_210_987_654_321);
        assert_eq!(a.tmin(b), DWord::new(-484_277_724_330_640_132_881));
        assert_eq!(a.tmax(b), DWord::new(12_820_080_082_354_220_368_683));
        assert_eq!(DWord::MAX.tmin(DWord::MIN), DWord::MIN);
        assert_eq!(DWord::MAX.tmax(DWord::MIN), DWord::MAX);
        assert_eq!(DWord::new(7).tmin(DWord::new(2)), DWord::new(-4));
        assert_eq!(DWord::new(7).tmax(DWord::new(2)), DWord::new(13));
    }

    #[test]
    fn dword_trit_shifts() {
        let a = DWord::new(12_345_678_901_234_567_890_123);
        assert_eq!(a.shl_trits(5), DWord::new(2_999_999_972_999_999_997_299_889));
        assert_eq!(a.shl_trits(30), DWord::new(9_185_011_626_620_913_171_373_170));
        assert_eq!(a.shr_trits(5), DWord::new(50_805_262_968_043_489_260));
        assert_eq!(DWord::new(-9_876_543_210_987_654_321).shr_trits(30), DWord::new(-47_970));
        assert_eq!(DWord::MAX.shr_trits(53), DWord::ONE);
        assert_eq!(DWord::ONE.shl_trits(53), DWord::new(19_383_245_667_680_019_896_796_723));
        assert_eq!(DWord::new(7).shl_trits(2), DWord::new(63));
        assert_eq!(DWord::new(8).shr_trits(1), DWord::new(3));
        assert_eq!(a.shl_trits(54), DWord::ZERO);
        assert_eq!(a.shr_trits(54), DWord::ZERO);
    }

    #[test]
    fn dword_wraps_at_its_edges() {
        assert_eq!(DWord::MAX.wrapping_add(DWord::ONE), DWord::MIN);
        assert_eq!(DWord::MIN.wrapping_sub(DWord::ONE), DWord::MAX);
        assert_eq!(
            DWord::wrapping_new(29_074_868_501_520_029_845_195_085),
            DWord::MIN
        );
        assert_eq!(
            DWord::MAX.wrapping_mul(DWord::MAX),
            DWord::new(-14_537_434_250_760_014_922_597_542)
        );
        assert_eq!(
            DWord::new(12_345_678_901_234_567_890_123)
                .wrapping_mul(DWord::new(-9_876_543_210_987_654_321)),
            DWord::new(26_153_252_821_929_571_339_533_129)
        );
    }

    #[test]
    fn dword_checked_and_exact() {
        assert_eq!(DWord::MAX.checked_add(DWord::ONE), None);
        assert_eq!(DWord::MAX.checked_mul(DWord::MAX), None);
        assert_eq!(DWord::MIN.checked_sub(DWord::ONE), None);
        let w = DWord::from(Word::MAX);
        assert_eq!((w + DWord::ONE).to_word(), None);
        assert_eq!((w * w) / w, w);
        assert_eq!(DWord::new(-7) % DWord::new(2), DWord::new(-1));
        assert_eq!(DWord::from(Word::MIN).to_word(), Some(Word::MIN));
        assert_eq!(-DWord::MIN, DWord::MAX);
    }

    /// Products of two values both past a word, which the model's
    /// random picks seldom reach: exact at the range's edge, None just
    /// past it, with every sign.
    #[test]
    fn checked_mul_past_a_word_on_both_sides() {
        let (m, w) = (i128::from(WORD_MOD), i128::from(WORD_MAX));
        let cases = [
            (m - 1, w + 1, Some(DWORD_MAX)),
            (m - 1, w + 2, None),
            (w + 1, w + 1, Some((w + 1) * (w + 1))),
            (m + 1, w, Some(DWORD_MAX)),
        ];
        for (a, b, want) in cases {
            for (sa, sb) in [(1, 1), (-1, 1), (1, -1), (-1, -1)] {
                let got = DWord::new(sa * a).checked_mul(DWord::new(sb * b));
                assert_eq!(got, want.map(|v| DWord::new(sa * sb * v)), "{a} {b} {sa} {sb}");
            }
        }
    }

    #[test]
    fn smaller_ternary_types_widen_freely() {
        assert_eq!(DWord::from(crate::Tryte::MIN), DWord::new(-9_841));
        assert_eq!(DWord::from(crate::Tryte::MAX), DWord::new(9_841));
        assert_eq!(DWord::from(crate::Trit::NEG), DWord::new(-1));
        assert_eq!(DWord::from(crate::Trit::POS), DWord::ONE);
        assert_eq!(DWord::from(crate::Trit::ZERO), DWord::ZERO);
    }

    #[test]
    #[should_panic(expected = "DWord overflow")]
    #[cfg(debug_assertions)]
    fn dword_overflow_aborts_in_tests() {
        let _ = DWord::MAX * DWord::new(2);
    }

    /// What `{}` writes for the same `i128`, at the edges, at 25!
    /// (`bin/rfact`'s largest), and over a seeded spread of the range.
    #[test]
    fn decimal_is_what_format_writes() {
        extern crate std;
        let check = |v: i128| {
            let mut got = std::vec::Vec::new();
            let mut calls = 0;
            DWord::new(v).write_decimal(&mut |b: &[u8]| {
                calls += 1;
                got.extend_from_slice(b)
            });
            assert_eq!(std::str::from_utf8(&got), Ok(std::format!("{v}").as_str()));
            assert_eq!(calls, 1, "one call to out");
        };
        let word = i128::from(crate::sys::WORD_MAX);
        for v in [0, 1, -1, 9, -9, 10, -10, word, word + 1, -word - 1, DWORD_MAX, -DWORD_MAX] {
            check(v);
        }
        check(15_511_210_043_330_985_984_000_000); // 25!
        let mut seed: u128 = 223;
        for _ in 0..10_000 {
            seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
            let v = i128::try_from(seed >> 40).unwrap() % (2 * DWORD_MAX + 1) - DWORD_MAX;
            check(v);
        }
    }

    #[test]
    fn compound_assignment_is_the_operator() {
        let mut d = DWord::new(5);
        d += DWord::MAX - DWord::new(5);
        assert_eq!(d, DWord::MAX);
        d -= DWord::MAX;
        assert_eq!(d, DWord::ZERO);
        d -= DWord::ONE;
        assert_eq!(d, DWord::new(-1));
    }

    #[test]
    #[should_panic(expected = "DWord division by zero")]
    fn dword_division_by_zero_aborts() {
        let _ = DWord::ONE / DWord::ZERO;
    }
}
