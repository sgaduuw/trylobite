//! `Tryte`: nine trits, the machine's smallest addressable unit.

use core::ops::Neg;

use crate::Word;

/// ±(3^9 − 1)/2, the largest tryte.
const TRYTE_MAX: i32 = 9_841;

/// A tryte: a value in ±9,841. Sums are worked out in `Word`s.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
#[cfg_attr(any(test, feature = "debug"), derive(Debug))]
pub struct Tryte(i32);

#[inline]
const fn in_range(v: i32) -> bool {
    -TRYTE_MAX <= v && v <= TRYTE_MAX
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

    /// The tryte `w`, if `w` is in ±9,841.
    #[inline]
    pub fn try_from_word(w: Word) -> Option<Tryte> {
        i32::try_from(w.to_i64()).ok().filter(|&v| in_range(v)).map(Tryte)
    }

    /// For `Word`'s `From`.
    #[inline]
    pub(crate) const fn to_i32(self) -> i32 {
        self.0
    }
}

impl Neg for Tryte {
    type Output = Tryte;
    #[inline]
    fn neg(self) -> Tryte {
        Tryte(-self.0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    #[should_panic(expected = "Tryte out of range")]
    fn new_out_of_range_aborts() {
        let _ = Tryte::new(9_842);
    }

    #[test]
    fn a_word_narrows_only_in_range() {
        let from = |v| Tryte::try_from_word(Word::new(v));
        assert_eq!((from(9_841), from(-9_841)), (Some(Tryte::MAX), Some(Tryte::MIN)));
        // 2^32 + 5 is 5 in 32 bits.
        for v in [9_842, -9_842, (1 << 32) + 5] {
            assert_eq!(from(v), None, "{v}");
        }
    }

    #[test]
    fn a_tryte_widens_and_negates() {
        assert_eq!(Word::from(Tryte::MIN), Word::new(-9_841));
        assert_eq!(-Tryte::MIN, Tryte::MAX);
    }
}
