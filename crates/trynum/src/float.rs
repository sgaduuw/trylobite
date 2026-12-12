//! `Float`: the machine's own floating point, one word.

use core::cmp::Ordering;
use core::num::FpCategory;
use core::ops::{Add, AddAssign, Div, DivAssign, Mul, MulAssign, Neg, Sub, SubAssign};

use crate::{Word, decimal, sys};

/// A ternary float (detrytus isa.md 7.11): one word, its exponent in
/// the top 6 trits and its significand in the other 21, worth
/// `M · 3^(E − 20)`. About 9.5 decimal digits over about 10^±173, with
/// subnormals below that, ±∞, and NaNs.
///
/// On detrytus each operation is one instruction, rounding to nearest
/// (ties toward zero); on the host, exact arithmetic rounded the same
/// way, edges included. There is no negative zero: the word 0 is 0.0.
/// The comparisons are IEEE's, a NaN unordered, so `Float` is
/// `PartialEq` and `PartialOrd` only; [`Float::total_cmp`] orders every
/// float, NaNs included. Rust's `f32` and `f64` are not used: they are
/// binary, and trylobite's Rust leaves them out (docs/rust-subset.md).
#[repr(transparent)]
#[derive(Clone, Copy, Default)]
#[cfg_attr(any(test, feature = "debug"), derive(Debug))]
pub struct Float(i64);

impl Float {
    pub const ZERO: Float = Float(0);
    /// E = 0, M = 3^20.
    pub const ONE: Float = Float(3_486_784_401);
    /// The default NaN, E = +364 and M = 0, which every operation that
    /// makes a NaN gives.
    pub const NAN: Float = Float(3_807_568_565_892);
    /// E = +364, M = +3^20.
    pub const INFINITY: Float = Float(3_807_568_565_892 + 3_486_784_401);
    /// E = +364, M = −3^20.
    pub const NEG_INFINITY: Float = Float(3_807_568_565_892 - 3_486_784_401);

    /// The float nearest the word `n` (`fcvt.f.i`): exact up to 21
    /// trits, ±5,230,176,601.
    #[inline]
    pub fn from_word(n: Word) -> Float {
        Float(sys::fcvt_f_i(n.to_i64()))
    }

    /// The word toward zero from this float, as Rust's `as` converts an
    /// `f64` (`fcvt.i.f.rtz`): past a word's range it is `Word::MIN` or
    /// `Word::MAX`, and a NaN is 0.
    #[inline]
    pub fn to_word(self) -> Word {
        word(sys::fcvt_i_f_rtz(self.0))
    }

    /// The word nearest this float (`fcvt.i.f`), saturating as
    /// [`Float::to_word`] does. A float is never half way between two
    /// words: its fraction has a finite ternary expansion.
    #[inline]
    pub fn to_word_round(self) -> Word {
        word(sys::fcvt_i_f(self.0))
    }

    /// The float whose encoding is the word `w`: every word is a float.
    #[inline]
    pub const fn from_trits(w: Word) -> Float {
        Float(w.to_i64())
    }

    /// The word that encodes this float, for storing it or looking at
    /// its exponent and significand.
    #[inline]
    pub const fn to_trits(self) -> Word {
        // SAFETY: the i64 inside is always a word, from a word or from a
        // builtin, which gives one.
        unsafe { Word::from_i64_unchecked(self.0) }
    }

    /// The square root, rounded once; a NaN below zero.
    #[inline]
    pub fn sqrt(self) -> Float {
        Float(sys::fsqrt(self.0))
    }

    /// `self × a + b`, rounded once (`fma`).
    #[inline]
    pub fn mul_add(self, a: Float, b: Float) -> Float {
        Float(sys::fma(self.0, a.0, b.0))
    }

    /// The lesser; a NaN is ignored, as `f64::min` ignores one.
    #[inline]
    pub fn min(self, o: Float) -> Float {
        Float(sys::fmin(self.0, o.0))
    }

    /// The greater; a NaN is ignored, as `f64::max` ignores one.
    #[inline]
    pub fn max(self, o: Float) -> Float {
        Float(sys::fmax(self.0, o.0))
    }

    /// The total order (`fcmp`): NaNs with a negative significand below
    /// −∞, other NaNs above +∞, as `f64::total_cmp` orders them.
    #[inline]
    pub fn total_cmp(&self, o: &Float) -> Ordering {
        sys::fcmp(self.0, o.0).cmp(&0)
    }

    /// What kind of float it is (`fclass`).
    #[inline]
    pub fn classify(self) -> FpCategory {
        match sys::fclass(self.0) {
            0 => FpCategory::Zero,
            1 => FpCategory::Nan,
            4 | -4 => FpCategory::Infinite,
            2 | -2 => FpCategory::Subnormal,
            _ => FpCategory::Normal,
        }
    }

    #[inline]
    pub fn is_nan(self) -> bool {
        sys::fclass(self.0) == 1
    }

    /// The float in decimal, as Rust's `{}` writes an `f64`: the fewest
    /// significant digits that read back as this float, the nearest of
    /// those to it (on a tie the one toward zero), positional with no
    /// exponent and no `.0` on a whole number, `-` first when negative;
    /// `NaN`, `inf` and `-inf`. Given to `out` in one call, at most 200
    /// bytes (the smallest subnormal has 182 zeros after the point).
    pub fn write_decimal<W: FnMut(&[u8])>(self, out: &mut W) {
        match self.classify() {
            FpCategory::Nan => out(b"NaN"),
            FpCategory::Infinite if self < Float::ZERO => out(b"-inf"),
            FpCategory::Infinite => out(b"inf"),
            FpCategory::Zero => out(b"0"),
            _ => {
                let (e, m) = decimal::fields(self.to_trits());
                let q = if e == -364 { -383 } else { e - 20 };
                let negative = m < Word::ZERO;
                let digits = decimal::shortest(if negative { -m } else { m }, q);
                decimal::write(negative, &digits, out);
            }
        }
    }
}

/// A converted word, which the conversions keep in range.
#[inline]
fn word(v: i64) -> Word {
    // SAFETY: fcvt.i.f and fcvt.i.f.rtz saturate at a word's bounds, on
    // the machine and in the host's model.
    unsafe { Word::from_i64_unchecked(v) }
}

/// Each arithmetic operator is the instruction, rounded to nearest:
/// there is nothing to check, since every result is a float.
macro_rules! arithmetic {
    ($($op:ident $f:ident $assign:ident $af:ident => $sys:ident),*) => {$(
        impl $op for Float {
            type Output = Float;
            #[inline]
            fn $f(self, o: Float) -> Float {
                Float(sys::$sys(self.0, o.0))
            }
        }

        impl $assign for Float {
            #[inline]
            fn $af(&mut self, o: Float) {
                *self = Float(sys::$sys(self.0, o.0));
            }
        }
    )*};
}

arithmetic! {
    Add add AddAssign add_assign => fadd,
    Sub sub SubAssign sub_assign => fsub,
    Mul mul MulAssign mul_assign => fmul,
    Div div DivAssign div_assign => fdiv
}

/// `0 − x`, as isa.md says to negate: the significand's trits flip and
/// the exponent stays. (Negating the word would negate both.) A NaN
/// gives the default NaN.
impl Neg for Float {
    type Output = Float;
    #[inline]
    fn neg(self) -> Float {
        Float(sys::fsub(0, self.0))
    }
}

/// `feq`: a NaN equals nothing, itself included.
impl PartialEq for Float {
    #[inline]
    fn eq(&self, o: &Float) -> bool {
        sys::feq(self.0, o.0) > 0
    }
}

/// `flt` and `fle`, each a trit: true, false, or 0 when a NaN makes the
/// pair unordered, which is false here, as IEEE has it.
impl PartialOrd for Float {
    #[inline]
    fn partial_cmp(&self, o: &Float) -> Option<Ordering> {
        if sys::flt(self.0, o.0) > 0 {
            Some(Ordering::Less)
        } else if sys::flt(o.0, self.0) > 0 {
            Some(Ordering::Greater)
        } else if sys::feq(self.0, o.0) > 0 {
            Some(Ordering::Equal)
        } else {
            None
        }
    }
    #[inline]
    fn lt(&self, o: &Float) -> bool {
        sys::flt(self.0, o.0) > 0
    }
    #[inline]
    fn le(&self, o: &Float) -> bool {
        sys::fle(self.0, o.0) > 0
    }
    #[inline]
    fn gt(&self, o: &Float) -> bool {
        sys::flt(o.0, self.0) > 0
    }
    #[inline]
    fn ge(&self, o: &Float) -> bool {
        sys::fle(o.0, self.0) > 0
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 3^20 and 3^21: M's top trit, E's unit.
    const T20: i64 = 3_486_784_401;
    const T21: i64 = 10_460_353_203;
    /// (3^21 − 1)/2 and (3^20 + 1)/2: the largest and smallest normal M.
    const M_MAX: i64 = 5_230_176_601;
    const M_NORMAL: i64 = 1_743_392_201;

    fn f(e: i64, m: i64) -> Float {
        Float(e * T21 + m)
    }

    fn n(v: i64) -> Float {
        Float::from_word(Word::new(v))
    }

    fn same(a: Float, b: Float) -> bool {
        a.0 == b.0
    }

    #[test]
    fn the_constants_are_their_encodings() {
        assert!(same(Float::ONE, f(0, T20)));
        assert!(same(Float::NAN, f(364, 0)));
        assert!(same(Float::INFINITY, f(364, T20)));
        assert!(same(Float::NEG_INFINITY, f(364, -T20)));
        assert!(same(n(1), Float::ONE) && same(n(0), Float::ZERO));
    }

    #[test]
    fn a_half_truncates_to_the_largest_float_one_exponent_down() {
        // ½ is 0.+++… in balanced ternary, so its top trit is at −1 and
        // truncating it keeps 21 trits of +: E = −1's largest.
        assert!(same(Float::ONE / n(2), f(-1, M_MAX)));
        assert!(same(-(Float::ONE / n(2)), f(-1, -M_MAX)));
    }

    #[test]
    fn a_value_just_under_a_bottom_rounds_down_an_exponent() {
        // E = −1's largest plus 2·3^−22 is M_NORMAL − 4/9 of E = 0's
        // place: its top trit is at 0, and truncating gives M_NORMAL, but
        // E = −1's largest is 2/9 away against M_NORMAL's 4/9.
        let half = f(-1, M_MAX);
        let two_ninths = f(-22, T20) + f(-22, T20); // 2·3^−22, exact
        assert!(same(half + two_ninths, half));
        assert!(same(-half - two_ninths, -half));
    }

    #[test]
    fn a_tie_a_third_of_a_place_under_the_bottom_goes_toward_zero() {
        // M_MAX + 1 at E = −1 is as near M_MAX there as M_NORMAL at E = 0.
        let half = f(-1, M_MAX);
        let unit = f(-21, T20); // 3^−21, one place of E = −1
        assert!(same(half + unit, half));
        // A third of that place more, and E = 0's bottom is nearer.
        let more = unit + f(-22, T20);
        assert!(same(half + more, f(0, M_NORMAL)));
    }

    #[test]
    fn products_and_quotients_round_once() {
        assert!(same(n(27) / n(10), Float(13_598_459_164)));
        let a = f(0, T20 + 1); // 1 + 3^−20
        assert!(same(a * a, f(0, T20 + 2)));
        // fma keeps the 3^−40 that a × a rounded away.
        assert!(same(a.mul_add(a, -f(0, T20 + 2)), f(-40, T20)));
        // 5/2 ties: 2.5 at E = 1 is half a place; toward zero.
        assert!(same(n(5) / n(2), f(1, (5 * 3_i64.pow(19) - 1) / 2)));
    }

    #[test]
    fn square_roots_round_to_nearest() {
        assert!(same(n(2).sqrt(), Float(4_931_057_789)));
        assert!(same(n(9).sqrt(), n(3)));
        // Its 27-trit root ends in six trits of + and the rest is over a
        // half: only the nearest root, not the floor, rounds it up.
        assert!(same(f(0, 1_743_392_407).sqrt(), Float(2_465_529_041)));
        assert!(same(Float::INFINITY.sqrt(), Float::INFINITY));
        assert!(n(-1).sqrt().is_nan() && Float::NEG_INFINITY.sqrt().is_nan());
    }

    #[test]
    fn subnormals_and_overflow() {
        let sub = f(-364, 1); // 3^−383, the smallest
        assert_eq!(sub.classify(), FpCategory::Subnormal);
        assert!(same(sub + sub, f(-364, 2)));
        // A third of it is under half of it: zero, never negative zero.
        assert!(same(sub / n(3), Float::ZERO) && same(-sub / n(3), Float::ZERO));
        let max = f(363, M_MAX);
        assert_eq!(max.classify(), FpCategory::Normal);
        assert!(same(max * n(3), Float::INFINITY) && same(-max - max, Float::NEG_INFINITY));
        assert!(same(n(1) / Float::ZERO, Float::INFINITY));
        // One place over the largest is the midpoint to the next float
        // up: a tie, toward zero, so still finite.
        assert!(same(max + f(343, T20), max));
    }

    #[test]
    // The point is that a NaN is neither less nor not less than a number.
    #[allow(clippy::neg_cmp_op_on_partial_ord)]
    fn nans_compare_unordered_and_sort_outside_the_infinities() {
        let nan = Float::NAN;
        assert!(nan != nan && !(nan < n(1)) && !(nan >= n(1)));
        assert_eq!(nan.partial_cmp(&n(1)), None);
        assert_eq!(nan.total_cmp(&Float::INFINITY), Ordering::Greater);
        let low_nan = f(364, -1);
        assert_eq!(low_nan.total_cmp(&Float::NEG_INFINITY), Ordering::Less);
        assert!(same(nan.min(n(2)), n(2)) && same(n(2).max(nan), n(2)));
        assert!((Float::INFINITY - Float::INFINITY).is_nan());
        assert!((Float::ZERO * Float::INFINITY).is_nan());
        assert_eq!(nan.classify(), FpCategory::Nan);
    }

    #[test]
    fn conversions_truncate_or_round_and_saturate() {
        let x = -(n(27) / n(10));
        assert_eq!(x.to_word(), Word::new(-2));
        assert_eq!(x.to_word_round(), Word::new(-3));
        assert_eq!(Float::INFINITY.to_word(), Word::MAX);
        assert_eq!(Float::NEG_INFINITY.to_word_round(), Word::MIN);
        assert_eq!(Float::NAN.to_word(), Word::ZERO);
        assert_eq!((n(3_000_000) * n(3_000_000)).to_word(), Word::MAX);
        // A word past 21 trits rounds: MAX is 27 trits of +, and the six
        // dropped are under half a place.
        assert!(same(Float::from_word(Word::MAX), f(26, M_MAX)));
        assert_eq!(
            Float::from_word(Word::new(M_MAX)).to_word(),
            Word::new(M_MAX)
        );
    }
}
