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
/// in every build. Two words inside, `hi × 3^27 + lo`: the high and low
/// 27 trits, as the machine holds a double word, so that every operation
/// is word instructions on detrytus.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Default)]
#[cfg_attr(any(test, feature = "debug"), derive(Debug))]
pub struct DWord {
    // hi must stay the first field: the derived order compares the
    // fields in turn, and high before low is the numeric order.
    hi: Word,
    lo: Word,
}

#[inline]
const fn in_range(v: i128) -> bool {
    -DWORD_MAX <= v && v <= DWORD_MAX
}

/// `v` reduced into a double word's balanced range.
const fn wrap(v: i128) -> i128 {
    let r = v.rem_euclid(DWORD_MOD);
    if r > DWORD_MAX { r - DWORD_MOD } else { r }
}

/// The double word `v`, already in range, as its two words.
const fn split(v: i128) -> DWord {
    let m = WORD_MOD as i128;
    let r = v.rem_euclid(m);
    let lo = if r > WORD_MAX as i128 { r - m } else { r };
    // |v| <= DWORD_MAX = WORD_MAX × 3^27 + WORD_MAX, so hi is a word.
    DWord { hi: Word::new(((v - lo) / m) as i64), lo: Word::new(lo as i64) }
}

/// Abort on an overflow that a debug build checks for.
#[inline]
const fn overflowed(d: Option<DWord>) -> DWord {
    match d {
        Some(d) => d,
        None => panic!("DWord overflow"),
    }
}

/// `a + b` wrapped, and the carry out of the word: -1, 0 or 1. A sum
/// that wraps lands on the wrong side of `a`, as in `Word::checked_add`.
#[inline]
fn add_carry(a: Word, b: Word) -> (Word, Word) {
    let r = a.wrapping_add(b);
    let carry = if b > Word::ZERO && r < a {
        Word::ONE
    } else if b < Word::ZERO && r > a {
        -Word::ONE
    } else {
        Word::ZERO
    };
    (r, carry)
}

/// 10^12, the most decimal digits a word holds whole.
const TWELVE_DIGITS: Word = Word::new(1_000_000_000_000);

/// 3^53 − 1 over 2: the largest double word that can be tripled.
const THIRD: DWord = DWord::new((DWORD_MOD / 3 - 1) / 2);

/// Truncating quotient and remainder (the dividend's sign), as `Word`'s.
/// `b` is not zero.
fn divrem(a: DWord, b: DWord) -> (DWord, DWord) {
    if a.hi == Word::ZERO && b.hi == Word::ZERO {
        let q = DWord::from(a.lo.wrapping_div(b.lo));
        return (q, DWord::from(a.lo.wrapping_rem(b.lo)));
    }
    // Long division in base 3 on the magnitudes: the divisor scaled up
    // by threes while it stays at most the dividend, then each trit of
    // the quotient (0, 1 or 2 subtractions) on the way back down.
    let (n, d) = (a.magnitude(), b.magnitude());
    let mut s = d;
    let mut k = 0;
    while s <= THIRD && s.shl_trits(1) <= n {
        s = s.shl_trits(1);
        k += 1;
    }
    let (mut q, mut r) = (DWord::ZERO, n);
    loop {
        // At most two: r < 3s on every step.
        for _ in 0..2 {
            if r >= s {
                r = r.wrapping_sub(s);
                q = q.wrapping_add(DWord::ONE);
            }
        }
        if k == 0 {
            break;
        }
        // s is d × 3^k, so this is exact.
        s = s.shr_trits(1);
        q = q.shl_trits(1);
        k -= 1;
    }
    let q = if (a < DWord::ZERO) != (b < DWord::ZERO) { -q } else { q };
    let r = if a < DWord::ZERO { -r } else { r };
    (q, r)
}

/// `w`'s digits, at least `width` of them, written backwards into `buf`
/// ending at `at`; returns where they start.
fn digits(buf: &mut [u8], mut at: usize, mut w: Word, width: usize) -> usize {
    let ten = Word::new(10);
    let end = at;
    loop {
        at -= 1;
        buf[at] = b'0' + (w % ten).to_u8().unwrap_or(0); // always 0 to 9
        w = w / ten;
        if w == Word::ZERO && end - at >= width {
            return at;
        }
    }
}

impl DWord {
    pub const MIN: DWord = DWord { hi: Word::MIN, lo: Word::MIN };
    pub const MAX: DWord = DWord { hi: Word::MAX, lo: Word::MAX };
    pub const ZERO: DWord = DWord { hi: Word::ZERO, lo: Word::ZERO };
    pub const ONE: DWord = DWord { hi: Word::ZERO, lo: Word::ONE };

    /// The double word `v`, which must be in range: out of range, it is
    /// a compile error in a const and aborts at run time. Splitting an
    /// i128 at run time brings in detrytus's 128-bit helper routines, so
    /// give it a const's place, or build from words with `From`.
    #[inline]
    pub const fn new(v: i128) -> DWord {
        if !in_range(v) {
            panic!("DWord out of range");
        }
        split(v)
    }

    /// `v` wrapped into a double word's range.
    #[inline]
    pub const fn wrapping_new(v: i128) -> DWord {
        split(wrap(v))
    }

    /// The double word `hi × 3^27 + lo`, as the kernel gives a time: its
    /// high and low words. Free, since a double word is kept so.
    #[inline]
    pub const fn from_words(hi: Word, lo: Word) -> DWord {
        DWord { hi, lo }
    }

    /// The high and low words, as `from_words` takes them.
    #[inline]
    pub const fn words(self) -> (Word, Word) {
        (self.hi, self.lo)
    }

    /// The word this holds, if it is in a word's range.
    #[inline]
    pub fn to_word(self) -> Option<Word> {
        if self.hi == Word::ZERO { Some(self.lo) } else { None }
    }

    /// The low words' carry goes into the high words' sum; the high
    /// word wraps, which wraps the double word.
    #[inline]
    pub fn wrapping_add(self, o: DWord) -> DWord {
        let (lo, carry) = add_carry(self.lo, o.lo);
        DWord { hi: self.hi.wrapping_add(o.hi).wrapping_add(carry), lo }
    }

    #[inline]
    pub fn wrapping_sub(self, o: DWord) -> DWord {
        self.wrapping_add(-o)
    }

    /// With `a = ah × 3^27 + al` and `b` alike, `a × b ≡ al × bl +
    /// (ah × bl + al × bh) × 3^27` modulo 3^54: the low product whole
    /// (`mul_wide`), and only the low words of the middle terms.
    pub fn wrapping_mul(self, o: DWord) -> DWord {
        let (lo, hi) = self.lo.mul_wide(o.lo);
        let mid = self.hi.wrapping_mul(o.lo).wrapping_add(self.lo.wrapping_mul(o.hi));
        DWord { hi: hi.wrapping_add(mid), lo }
    }

    /// The high words' sum and the low words' carry each carry out at
    /// most one; the sum is exact when those carries cancel.
    #[inline]
    pub fn checked_add(self, o: DWord) -> Option<DWord> {
        let (lo, c0) = add_carry(self.lo, o.lo);
        let (h, c1) = add_carry(self.hi, o.hi);
        let (hi, c2) = add_carry(h, c0);
        if c1.wrapping_add(c2) == Word::ZERO { Some(DWord { hi, lo }) } else { None }
    }

    #[inline]
    pub fn checked_sub(self, o: DWord) -> Option<DWord> {
        self.checked_add(-o)
    }

    /// Two words' product always fits, and `mul_wide` gives it whole.
    /// Past a word, the wrapped product is exact when dividing it by
    /// one side gives back the other with nothing over.
    pub fn checked_mul(self, o: DWord) -> Option<DWord> {
        if self.hi == Word::ZERO && o.hi == Word::ZERO {
            let (lo, hi) = self.lo.mul_wide(o.lo);
            return Some(DWord { hi, lo });
        }
        let p = self.wrapping_mul(o);
        // The side past a word is not zero.
        let (by, other) = if self.hi != Word::ZERO { (self, o) } else { (o, self) };
        let (q, r) = divrem(p, by);
        if q == other && r == DWord::ZERO { Some(p) } else { None }
    }

    /// The range is symmetric: the magnitude is a double word too.
    #[inline]
    fn magnitude(self) -> DWord {
        if self < DWord::ZERO { -self } else { self }
    }

    /// Trit by trit, the lesser of each pair (Kleene AND), a word at a
    /// time with `Word::tmin`.
    pub fn tmin(self, o: DWord) -> DWord {
        DWord { hi: self.hi.tmin(o.hi), lo: self.lo.tmin(o.lo) }
    }

    /// Trit by trit, the greater of each pair (Kleene OR).
    pub fn tmax(self, o: DWord) -> DWord {
        DWord { hi: self.hi.tmax(o.hi), lo: self.lo.tmax(o.lo) }
    }

    /// Shifted left by `n` trits, wrapping: `self × 3^n`, wrapped.
    /// 54 or more gives 0.
    pub fn shl_trits(self, n: u32) -> DWord {
        match n {
            // The low word's top n trits move to the bottom of the high.
            0..27 => DWord {
                hi: self.hi.shl_trits(n).wrapping_add(self.lo.shr_trits(27 - n)),
                lo: self.lo.shl_trits(n),
            },
            27..54 => DWord { hi: self.lo.shl_trits(n - 27), lo: Word::ZERO },
            _ => DWord::ZERO,
        }
    }

    /// Shifted right by `n` trits: the low `n` trits dropped, which is
    /// `self / 3^n` rounded to nearest. 54 or more gives 0.
    pub fn shr_trits(self, n: u32) -> DWord {
        match n {
            // The high word's low n trits move to the top of the low;
            // the wrapping shift keeps just those.
            0..27 => DWord {
                hi: self.hi.shr_trits(n),
                lo: self.lo.shr_trits(n).wrapping_add(self.hi.shl_trits(27 - n)),
            },
            27..54 => DWord { hi: Word::ZERO, lo: self.hi.shr_trits(n - 27) },
            _ => DWord::ZERO,
        }
    }

    /// The double word in decimal, as `{}` writes an `i128`: a `-` first
    /// when it is negative, then its digits, given to `out` in one call,
    /// as `Word::write_decimal` does. The magnitude goes in parts of 12
    /// digits, each a word: at most 2 digits, 12 and 12.
    pub fn write_decimal<W: FnMut(&[u8])>(self, out: &mut W) {
        let mut buf = [0u8; 27]; // a sign and DWORD_MAX's 26 digits
        let part = DWord::from(TWELVE_DIGITS);
        let (rest, low) = divrem(self.magnitude(), part);
        let (head, mid) = divrem(rest, part);
        // Each part is under 10^12, a word (its lo); only the leading
        // one is written without its zeros.
        let mut at = buf.len();
        if rest == DWord::ZERO {
            at = digits(&mut buf, at, low.lo, 1);
        } else {
            at = digits(&mut buf, at, low.lo, 12);
            if head == DWord::ZERO {
                at = digits(&mut buf, at, mid.lo, 1);
            } else {
                at = digits(&mut buf, at, mid.lo, 12);
                at = digits(&mut buf, at, head.lo, 1);
            }
        }
        if self < DWord::ZERO {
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
        if o == DWord::ZERO {
            panic!("DWord division by zero");
        }
        divrem(self, o).0
    }
}

/// The dividend's sign, as `Word`'s; a zero divisor aborts.
impl Rem for DWord {
    type Output = DWord;
    #[inline]
    fn rem(self, o: DWord) -> DWord {
        if o == DWord::ZERO {
            panic!("DWord division by zero");
        }
        divrem(self, o).1
    }
}

/// Each word negated: the range is symmetric, so nothing overflows.
impl Neg for DWord {
    type Output = DWord;
    #[inline]
    fn neg(self) -> DWord {
        DWord { hi: -self.hi, lo: -self.lo }
    }
}

impl From<Word> for DWord {
    #[inline]
    fn from(w: Word) -> DWord {
        DWord { hi: Word::ZERO, lo: w }
    }
}

impl From<Tryte> for DWord {
    #[inline]
    fn from(t: Tryte) -> DWord {
        DWord::from(Word::from(t))
    }
}

impl From<Trit> for DWord {
    #[inline]
    fn from(t: Trit) -> DWord {
        DWord::from(Word::from(t))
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

    /// A double word is hi × 3^27 + lo: the two words a time comes in.
    #[test]
    fn dword_from_its_two_words_and_back() {
        let h: i64 = 3_812_798_742_493; // a word's most; 3^27 is 2h + 1
        let cases = [(0, 0), (0, 1), (1, -1), (-1, 1), (5, h), (-5, -h), (h, h), (-h, -h), (7, -3)];
        for (hi, lo) in cases {
            let d = DWord::from_words(Word::new(hi), Word::new(lo));
            assert_eq!(d, DWord::new(i128::from(hi) * i128::from(2 * h + 1) + i128::from(lo)));
            assert_eq!(d.words(), (Word::new(hi), Word::new(lo)));
        }
        assert_eq!(DWord::from_words(Word::MAX, Word::MAX), DWord::MAX);
        assert_eq!(DWord::MIN.words(), (Word::MIN, Word::MIN));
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
