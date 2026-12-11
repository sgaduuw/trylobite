//! `B32` and `B64`: binary values, for algorithms defined in binary.
//!
//! SHA-256, the curve arithmetic, IP checksums and binary protocol fields
//! are defined on 32- and 64-bit words, so their code needs a binary
//! width. These types give it one, with wrapping arithmetic as the
//! algorithms expect, and no arithmetic operators, so that `+` is never
//! applied to a binary value by accident: a binary sum is always spelt
//! `wrapping_add`.

use core::ops::{BitAnd, BitOr, BitXor, Not};

macro_rules! binary {
    ($name:ident, $int:ty, $bytes:literal, $to:ident, $from:ident, $doc:literal) => {
        #[doc = $doc]
        #[repr(transparent)]
        #[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Default)]
        #[cfg_attr(any(test, feature = "debug"), derive(Debug))]
        pub struct $name($int);

        impl $name {
            /// The value of a binary integer, at the cryptography boundary.
            #[inline]
            pub const fn $from(v: $int) -> $name {
                $name(v)
            }

            /// The binary integer, at the cryptography boundary.
            #[inline]
            pub const fn $to(self) -> $int {
                self.0
            }

            #[inline]
            pub const fn wrapping_add(self, o: $name) -> $name {
                $name(self.0.wrapping_add(o.0))
            }

            #[inline]
            pub const fn wrapping_sub(self, o: $name) -> $name {
                $name(self.0.wrapping_sub(o.0))
            }

            #[inline]
            pub const fn wrapping_mul(self, o: $name) -> $name {
                $name(self.0.wrapping_mul(o.0))
            }

            /// Shifted left by `n` bits; the full width or more gives 0,
            /// rather than the count taken modulo the width.
            #[inline]
            pub const fn shl(self, n: u32) -> $name {
                match self.0.checked_shl(n) {
                    Some(v) => $name(v),
                    None => $name(0),
                }
            }

            /// Shifted right by `n` bits, zeros coming in; the full width
            /// or more gives 0.
            #[inline]
            pub const fn shr(self, n: u32) -> $name {
                match self.0.checked_shr(n) {
                    Some(v) => $name(v),
                    None => $name(0),
                }
            }

            /// Only bit `i` set; 0 for `i` at the full width or past it,
            /// as `shl` gives.
            #[inline]
            pub const fn bit(i: usize) -> $name {
                if i < <$int>::BITS as usize { $name(1 << i) } else { $name(0) }
            }

            /// How many bits are set.
            #[inline]
            pub const fn count_ones(self) -> usize {
                self.0.count_ones() as usize
            }

            #[inline]
            pub const fn rotate_left(self, n: u32) -> $name {
                $name(self.0.rotate_left(n))
            }

            #[inline]
            pub const fn rotate_right(self, n: u32) -> $name {
                $name(self.0.rotate_right(n))
            }

            #[inline]
            pub const fn from_be_bytes(b: [u8; $bytes]) -> $name {
                $name(<$int>::from_be_bytes(b))
            }

            #[inline]
            pub const fn to_be_bytes(self) -> [u8; $bytes] {
                self.0.to_be_bytes()
            }

            #[inline]
            pub const fn from_le_bytes(b: [u8; $bytes]) -> $name {
                $name(<$int>::from_le_bytes(b))
            }

            #[inline]
            pub const fn to_le_bytes(self) -> [u8; $bytes] {
                self.0.to_le_bytes()
            }
        }

        impl BitAnd for $name {
            type Output = $name;
            #[inline]
            fn bitand(self, o: $name) -> $name {
                $name(self.0 & o.0)
            }
        }

        impl BitOr for $name {
            type Output = $name;
            #[inline]
            fn bitor(self, o: $name) -> $name {
                $name(self.0 | o.0)
            }
        }

        impl BitXor for $name {
            type Output = $name;
            #[inline]
            fn bitxor(self, o: $name) -> $name {
                $name(self.0 ^ o.0)
            }
        }

        impl Not for $name {
            type Output = $name;
            #[inline]
            fn not(self) -> $name {
                $name(!self.0)
            }
        }
    };
}

binary!(B32, u32, 4, to_u32, from_u32, "A 32-bit binary value.");
binary!(B64, u64, 8, to_u64, from_u64, "A 64-bit binary value.");

impl B32 {
    /// A length or count as a binary field, as SSH and the net protocols
    /// write them: None past `u32::MAX`, rather than cut.
    #[inline]
    pub fn from_usize(v: usize) -> Option<B32> {
        u32::try_from(v).ok().map(B32)
    }

    /// The field as a length or count. Every target trylobite builds
    /// for has a `usize` of 32 bits or more.
    #[inline]
    pub const fn to_usize(self) -> usize {
        self.0 as usize
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn binary_wraps_like_binary() {
        assert_eq!(
            B32::from_u32(u32::MAX).wrapping_add(B32::from_u32(1)),
            B32::from_u32(0)
        );
        assert_eq!(B32::from_u32(1).rotate_right(1), B32::from_u32(0x8000_0000));
    }

    #[test]
    fn binary_shifts_bytes_and_bits() {
        assert_eq!(B32::from_u32(1).shl(31), B32::from_u32(0x8000_0000));
        assert_eq!(B32::from_u32(1).shl(32), B32::from_u32(0));
        assert_eq!(B32::from_u32(u32::MAX).shr(32), B32::from_u32(0));
        assert_eq!(B32::from_u32(0x8000_0000).shr(31), B32::from_u32(1));
        assert_eq!(B32::from_u32(0x8000_0001).rotate_left(1), B32::from_u32(3));
        assert_eq!(B32::from_be_bytes([1, 2, 3, 4]).to_u32(), 0x0102_0304);
        assert_eq!(B32::from_u32(0x0102_0304).to_le_bytes(), [4, 3, 2, 1]);
        assert_eq!(
            B64::from_le_bytes([1, 0, 0, 0, 0, 0, 0, 0x80]).to_u64(),
            0x8000_0000_0000_0001
        );
        assert_eq!(B64::from_u64(7).to_be_bytes(), [0, 0, 0, 0, 0, 0, 0, 7]);
        assert_eq!(
            B64::from_u64(0).wrapping_sub(B64::from_u64(1)),
            B64::from_u64(u64::MAX)
        );
        assert_eq!(
            B64::from_u64(1 << 63).wrapping_mul(B64::from_u64(2)),
            B64::from_u64(0)
        );
        assert_eq!(B64::from_u64(1).shl(64), B64::from_u64(0));
        let (a, b) = (B32::from_u32(0b1100), B32::from_u32(0b1010));
        assert_eq!(
            (a & b, a | b, a ^ b),
            (
                B32::from_u32(0b1000),
                B32::from_u32(0b1110),
                B32::from_u32(0b0110)
            )
        );
        assert_eq!(!B32::from_u32(0), B32::from_u32(u32::MAX));
        assert!(B32::from_u32(1) < B32::from_u32(u32::MAX));
    }

    #[test]
    fn b32_holds_a_length_to_u32_max() {
        assert_eq!(B32::from_usize(0), Some(B32::from_u32(0)));
        assert_eq!(
            B32::from_usize(u32::MAX as usize),
            Some(B32::from_u32(u32::MAX))
        );
        assert_eq!(B32::from_usize(u32::MAX as usize + 1), None);
        assert_eq!(B32::from_u32(0).to_usize(), 0);
        assert_eq!(B32::from_u32(u32::MAX).to_usize(), u32::MAX as usize);
    }

    #[test]
    fn single_bits_and_counts() {
        assert_eq!(B32::bit(0), B32::from_u32(1));
        assert_eq!(B32::bit(31), B32::from_u32(0x8000_0000));
        assert_eq!(B32::bit(32), B32::from_u32(0));
        assert_eq!(B32::bit(usize::MAX), B32::from_u32(0));
        assert_eq!(B64::bit(63), B64::from_u64(1 << 63));
        assert_eq!(B64::bit(64), B64::from_u64(0));
        assert_eq!(B32::from_u32(0).count_ones(), 0);
        assert_eq!(B32::from_u32(0xF0F0_0001).count_ones(), 9);
        assert_eq!(B32::from_u32(u32::MAX).count_ones(), 32);
        assert_eq!(B64::from_u64(u64::MAX).count_ones(), 64);
    }
}
