//! `B32`: a 32-bit binary value, for a set kept a bit to a member. It has
//! no arithmetic operators, so that `+` is never applied to a binary value
//! by accident: a binary difference is spelt `wrapping_sub`.

use core::ops::{BitAnd, BitOr, Not};

/// A 32-bit binary value.
#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(any(test, feature = "debug"), derive(Debug))]
pub struct B32(u32);

impl B32 {
    #[inline]
    pub const fn from_u32(v: u32) -> B32 {
        B32(v)
    }

    #[inline]
    pub const fn wrapping_sub(self, o: B32) -> B32 {
        B32(self.0.wrapping_sub(o.0))
    }

    /// Shifted right by `n` bits, zeros coming in; 32 or more gives 0.
    #[inline]
    pub const fn shr(self, n: usize) -> B32 {
        if n < 32 { B32(self.0 >> n) } else { B32(0) }
    }

    /// Only bit `i` set; 0 for `i` at 32 or past it.
    #[inline]
    pub const fn bit(i: usize) -> B32 {
        if i < 32 { B32(1 << i) } else { B32(0) }
    }

    /// How many bits are set.
    #[inline]
    pub const fn count_ones(self) -> usize {
        self.0.count_ones() as usize
    }
}

impl BitAnd for B32 {
    type Output = B32;
    #[inline]
    fn bitand(self, o: B32) -> B32 {
        B32(self.0 & o.0)
    }
}

impl BitOr for B32 {
    type Output = B32;
    #[inline]
    fn bitor(self, o: B32) -> B32 {
        B32(self.0 | o.0)
    }
}

impl Not for B32 {
    type Output = B32;
    #[inline]
    fn not(self) -> B32 {
        B32(!self.0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const B: fn(u32) -> B32 = B32::from_u32;

    #[test]
    fn binary_operations() {
        assert_eq!(B(0).wrapping_sub(B(1)), B(u32::MAX));
        assert_eq!((B(0b1100) & B(0b1010), B(0b1100) | B(0b1010)), (B(0b1000), B(0b1110)));
        assert_eq!(!B(0), B(u32::MAX));
    }

    #[test]
    fn single_bits_and_counts() {
        assert_eq!((B32::bit(0), B32::bit(31)), (B(1), B(0x8000_0000)));
        assert_eq!((B32::bit(32), B32::bit(usize::MAX)), (B(0), B(0)));
        for (v, n) in [(0, 0), (0xF0F0_0001, 9), (u32::MAX, 32)] {
            assert_eq!(B(v).count_ones(), n);
        }
    }

    /// A count at 32 or past it is never taken modulo 32.
    #[test]
    fn a_long_shift_clears() {
        assert_eq!(B(0x8000_0000).shr(31), B(1));
        for n in [32, 33, 1000, usize::MAX] {
            assert_eq!(B(u32::MAX).shr(n), B(0));
        }
    }
}
