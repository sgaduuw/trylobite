//! `Trit`: one balanced ternary digit.

use core::ops::Neg;

use crate::Word;

/// A trit: −1, 0 or +1.
///
/// An `i8` inside (ruling 3): one tryte in memory on detrytus.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Default)]
#[cfg_attr(any(test, feature = "debug"), derive(Debug))]
pub struct Trit(i8);

impl Trit {
    pub const NEG: Trit = Trit(-1);
    pub const ZERO: Trit = Trit(0);
    pub const POS: Trit = Trit(1);

    /// The trit `w`, if `w` is −1, 0 or +1.
    #[inline]
    pub fn try_from_word(w: Word) -> Option<Trit> {
        match w.to_i64() {
            -1 => Some(Trit::NEG),
            0 => Some(Trit::ZERO),
            1 => Some(Trit::POS),
            _ => None,
        }
    }

    /// The lesser of the two (Kleene AND).
    #[inline]
    pub fn tmin(self, o: Trit) -> Trit {
        if self < o { self } else { o }
    }

    /// The greater of the two (Kleene OR).
    #[inline]
    pub fn tmax(self, o: Trit) -> Trit {
        if self > o { self } else { o }
    }

    /// For the wider types' `From`.
    #[inline]
    pub(crate) const fn to_i8(self) -> i8 {
        self.0
    }
}

impl Neg for Trit {
    type Output = Trit;
    #[inline]
    fn neg(self) -> Trit {
        Trit(-self.0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Word;

    #[test]
    fn trit_from_word() {
        assert_eq!(Trit::try_from_word(Word::new(-1)), Some(Trit::NEG));
        assert_eq!(Trit::try_from_word(Word::new(2)), None);
        assert_eq!(-Trit::POS, Trit::NEG);
        assert_eq!(Trit::POS.tmin(Trit::NEG), Trit::NEG);
        assert_eq!(Trit::ZERO.tmax(Trit::NEG), Trit::ZERO);
    }
}
