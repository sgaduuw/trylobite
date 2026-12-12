//! `Tryte`: nine trits, the machine's smallest addressable unit.

use core::ops::{Add, Div, Mul, Neg, Rem, Sub};

use crate::{Trit, Word};

/// ±(3^9 − 1)/2, the largest tryte.
const TRYTE_MAX: i32 = 9_841;
/// 3^9, the number of trytes.
const TRYTE_MOD: i32 = 19_683;

/// A tryte: a value in ±9,841.
///
/// Its arithmetic follows `Word`'s rules: an overflow wraps in a release
/// build and aborts under `debug_assertions`, and division by zero aborts
/// in every build. There are no tryte instructions, so the operations
/// are plain integer arithmetic, the same on the host as on detrytus.
/// An `i32` inside (ruling 3): one binary load on detrytus.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Default)]
#[cfg_attr(any(test, feature = "debug"), derive(Debug))]
pub struct Tryte(i32);

#[inline]
const fn in_range(v: i32) -> bool {
    -TRYTE_MAX <= v && v <= TRYTE_MAX
}

/// `v` reduced into a tryte's balanced range; `rem_euclid` first keeps
/// every step inside an `i32`.
#[inline]
const fn wrap(v: i32) -> i32 {
    let r = v.rem_euclid(TRYTE_MOD);
    if r > TRYTE_MAX { r - TRYTE_MOD } else { r }
}

/// Abort on an overflow that a debug build checks for.
#[inline]
const fn overflowed(t: Option<Tryte>) -> Tryte {
    match t {
        Some(t) => t,
        None => panic!("Tryte overflow"),
    }
}

impl Tryte {
    pub const MIN: Tryte = Tryte(-TRYTE_MAX);
    pub const MAX: Tryte = Tryte(TRYTE_MAX);
    pub const ZERO: Tryte = Tryte(0);
    pub const ONE: Tryte = Tryte(1);

    /// The tryte `v`, which must be in range: out of range, it is a
    /// compile error in a const and aborts at run time.
    #[inline]
    pub const fn new(v: i32) -> Tryte {
        if !in_range(v) {
            panic!("Tryte out of range");
        }
        Tryte(v)
    }

    /// The tryte `v`, unchecked. For a value a builtin produced (`tex`
    /// of nine trits), which is in range by construction: the check
    /// `new` makes on every tryte of a path never fails there, and
    /// #220 measured what it costs.
    /// `Word::from_i64_unchecked` is its twin. Debug builds assert the
    /// range.
    ///
    /// # Safety
    ///
    /// SAFETY: the caller guarantees `v` is in ±9,841. A tryte outside
    /// its range breaks the arithmetic that assumes it, though no memory.
    #[inline(always)]
    pub const unsafe fn from_i32_unchecked(v: i32) -> Tryte {
        debug_assert!(in_range(v), "Tryte out of range");
        Tryte(v)
    }

    /// `v` wrapped into a tryte's range.
    #[inline]
    pub const fn wrapping_new(v: i32) -> Tryte {
        Tryte(wrap(v))
    }

    /// The tryte `w`, if `w` is in ±9,841.
    #[inline]
    pub fn try_from_word(w: Word) -> Option<Tryte> {
        match w.to_i32() {
            Some(v) if in_range(v) => Some(Tryte(v)),
            _ => None,
        }
    }

    /// The tryte as an octet, if it is 0 to 255.
    #[inline]
    pub fn to_u8(self) -> Option<u8> {
        u8::try_from(self.0).ok()
    }

    // Two trytes' sum, difference or product (at most 9,841², about
    // 9.7 × 10^7) fits an i32, so each is exact before it is wrapped.
    #[inline]
    pub fn wrapping_add(self, o: Tryte) -> Tryte {
        Tryte(wrap(self.0 + o.0))
    }

    #[inline]
    pub fn wrapping_sub(self, o: Tryte) -> Tryte {
        Tryte(wrap(self.0 - o.0))
    }

    #[inline]
    pub fn wrapping_mul(self, o: Tryte) -> Tryte {
        Tryte(wrap(self.0 * o.0))
    }

    /// As the machine divides words: truncating. The range is
    /// symmetric, so nothing overflows; a zero divisor panics, as
    /// `Word`'s does on the host and traps on detrytus.
    #[inline]
    pub fn wrapping_div(self, o: Tryte) -> Tryte {
        Tryte(self.0 / o.0)
    }

    /// The dividend's sign; a zero divisor panics, as for `wrapping_div`.
    #[inline]
    pub fn wrapping_rem(self, o: Tryte) -> Tryte {
        Tryte(self.0 % o.0)
    }

    #[inline]
    pub fn checked_add(self, o: Tryte) -> Option<Tryte> {
        exact(self.0 + o.0)
    }

    #[inline]
    pub fn checked_sub(self, o: Tryte) -> Option<Tryte> {
        exact(self.0 - o.0)
    }

    #[inline]
    pub fn checked_mul(self, o: Tryte) -> Option<Tryte> {
        exact(self.0 * o.0)
    }

    #[inline]
    pub fn checked_div(self, o: Tryte) -> Option<Tryte> {
        if o.0 == 0 {
            None
        } else {
            Some(self.wrapping_div(o))
        }
    }

    /// For `Word`'s `From`.
    #[inline]
    pub(crate) const fn to_i32(self) -> i32 {
        self.0
    }
}

#[inline]
fn exact(v: i32) -> Option<Tryte> {
    if in_range(v) { Some(Tryte(v)) } else { None }
}

impl Add for Tryte {
    type Output = Tryte;
    #[inline]
    fn add(self, o: Tryte) -> Tryte {
        if cfg!(debug_assertions) {
            overflowed(self.checked_add(o))
        } else {
            self.wrapping_add(o)
        }
    }
}

impl Sub for Tryte {
    type Output = Tryte;
    #[inline]
    fn sub(self, o: Tryte) -> Tryte {
        if cfg!(debug_assertions) {
            overflowed(self.checked_sub(o))
        } else {
            self.wrapping_sub(o)
        }
    }
}

impl Mul for Tryte {
    type Output = Tryte;
    #[inline]
    fn mul(self, o: Tryte) -> Tryte {
        if cfg!(debug_assertions) {
            overflowed(self.checked_mul(o))
        } else {
            self.wrapping_mul(o)
        }
    }
}

/// As `Word`'s: a zero divisor aborts in every build.
impl Div for Tryte {
    type Output = Tryte;
    #[inline]
    fn div(self, o: Tryte) -> Tryte {
        match self.checked_div(o) {
            Some(q) => q,
            None => panic!("Tryte division by zero"),
        }
    }
}

impl Rem for Tryte {
    type Output = Tryte;
    #[inline]
    fn rem(self, o: Tryte) -> Tryte {
        if o.0 == 0 {
            panic!("Tryte division by zero");
        }
        self.wrapping_rem(o)
    }
}

impl Neg for Tryte {
    type Output = Tryte;
    #[inline]
    fn neg(self) -> Tryte {
        Tryte(-self.0)
    }
}

impl From<Trit> for Tryte {
    #[inline]
    fn from(t: Trit) -> Tryte {
        Tryte(i32::from(t.to_i8()))
    }
}

impl From<u8> for Tryte {
    #[inline]
    fn from(v: u8) -> Tryte {
        Tryte(i32::from(v))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Word;

    #[test]
    fn an_unchecked_tryte_in_range_is_the_tryte() {
        // SAFETY: each value is in ±9,841.
        let [a, b, c] = unsafe {
            [
                Tryte::from_i32_unchecked(-9_841),
                Tryte::from_i32_unchecked(0),
                Tryte::from_i32_unchecked(9_841),
            ]
        };
        assert_eq!((a, b, c), (Tryte::MIN, Tryte::ZERO, Tryte::MAX));
    }

    #[test]
    #[should_panic(expected = "Tryte out of range")]
    #[cfg(debug_assertions)]
    fn an_unchecked_tryte_out_of_range_aborts_in_tests() {
        // SAFETY: none; the value is out of range on purpose.
        let _ = unsafe { Tryte::from_i32_unchecked(9_842) };
    }

    #[test]
    fn tryte_edges() {
        assert_eq!(Tryte::MAX.wrapping_add(Tryte::ONE), Tryte::MIN);
        assert_eq!(Tryte::try_from_word(Word::new(9_842)), None);
        assert_eq!(Word::from(Tryte::MAX), Word::new(9_841));
    }

    #[test]
    #[should_panic(expected = "Tryte overflow")]
    #[cfg(debug_assertions)]
    fn tryte_overflow_aborts_in_tests() {
        let _ = Tryte::MAX + Tryte::ONE;
    }

    #[test]
    #[cfg(not(debug_assertions))]
    fn tryte_overflow_wraps_in_release() {
        assert_eq!(Tryte::MAX + Tryte::ONE, Tryte::MIN);
        assert_eq!(Tryte::new(100) * Tryte::new(100), Tryte::new(-9_683));
    }

    #[test]
    fn tryte_wrapping_and_checked() {
        assert_eq!(Tryte::MIN.wrapping_sub(Tryte::ONE), Tryte::MAX);
        assert_eq!(
            Tryte::new(100).wrapping_mul(Tryte::new(100)),
            Tryte::new(-9_683)
        );
        assert_eq!(Tryte::wrapping_new(-9_842), Tryte::MAX);
        assert_eq!(Tryte::new(100).checked_mul(Tryte::new(100)), None);
        assert_eq!(Tryte::MIN.checked_sub(Tryte::ONE), None);
        assert_eq!(Tryte::new(5).checked_div(Tryte::ZERO), None);
        assert_eq!(Tryte::new(-7) / Tryte::new(2), Tryte::new(-3));
        assert_eq!(Tryte::new(-7) % Tryte::new(2), Tryte::new(-1));
        assert_eq!(-Tryte::MIN, Tryte::MAX);
    }

    #[test]
    #[should_panic(expected = "attempt to divide by zero")]
    fn tryte_wrapping_division_by_zero_panics() {
        let _ = Tryte::new(5).wrapping_div(Tryte::ZERO);
    }

    #[test]
    #[should_panic(expected = "attempt to calculate the remainder with a divisor of zero")]
    fn tryte_wrapping_remainder_by_zero_panics() {
        let _ = Tryte::new(5).wrapping_rem(Tryte::ZERO);
    }

    #[test]
    #[should_panic(expected = "Tryte division by zero")]
    fn tryte_division_by_zero_aborts() {
        let _ = Tryte::new(7) / Tryte::ZERO;
    }

    #[test]
    #[should_panic(expected = "Tryte out of range")]
    fn tryte_new_out_of_range_aborts() {
        let _ = Tryte::new(9_842);
    }

    #[test]
    fn tryte_conversions() {
        assert_eq!(Tryte::try_from_word(Word::new(-9_841)), Some(Tryte::MIN));
        assert_eq!(Tryte::try_from_word(Word::new(1 << 40)), None);
        assert_eq!(Tryte::new(255).to_u8(), Some(255));
        assert_eq!(Tryte::new(256).to_u8(), None);
        assert_eq!(Tryte::new(-1).to_u8(), None);
        assert_eq!(Tryte::from(200u8), Tryte::new(200));
        assert_eq!(Tryte::from(crate::Trit::POS), Tryte::ONE);
    }
}
