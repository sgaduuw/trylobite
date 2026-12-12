//! `B32` and `B64`: binary values, for algorithms defined in binary.
//!
//! SHA-256, the curve arithmetic, IP checksums and binary protocol fields
//! are defined on 32- and 64-bit words, so their code needs a binary
//! width. These types give it one, with wrapping arithmetic as the
//! algorithms expect, and no arithmetic operators, so that `+` is never
//! applied to a binary value by accident: a binary sum is always spelt
//! `wrapping_add`.

use core::ops::{BitAnd, BitOr, BitXor, Not};

use crate::Word;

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
            /// rather than the count taken modulo the width. The count
            /// is a `usize`, as `bit`'s index is, so a count that is a
            /// length or a prefix needs no cast.
            #[inline]
            pub const fn shl(self, n: usize) -> $name {
                if n < <$int>::BITS as usize {
                    $name(self.0 << n)
                } else {
                    $name(0)
                }
            }

            /// Shifted right by `n` bits, zeros coming in; the full width
            /// or more gives 0.
            #[inline]
            pub const fn shr(self, n: usize) -> $name {
                if n < <$int>::BITS as usize {
                    $name(self.0 >> n)
                } else {
                    $name(0)
                }
            }

            /// Only bit `i` set; 0 for `i` at the full width or past it,
            /// as `shl` gives.
            #[inline]
            pub const fn bit(i: usize) -> $name {
                if i < <$int>::BITS as usize {
                    $name(1 << i)
                } else {
                    $name(0)
                }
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

    /// A word as a binary field, if it is 0 to `u32::MAX`: None for a
    /// negative word or one past 32 bits, rather than cut. For a value a
    /// client hands over (an address, a port, a mode), where an
    /// out-of-range one is an error to answer, not to wrap.
    #[inline]
    pub fn from_word(w: Word) -> Option<B32> {
        w.to_u32().map(B32)
    }

    /// A word's value modulo 2^32, as a binary counter takes it: the low
    /// 32 bits of the word's two's-complement value, so `-1` is
    /// `u32::MAX`. For a value that is a binary counter by definition (a
    /// sequence number seeded from the clock), where wrapping is the
    /// point; use `from_word` for a value that must fit. It stays on the
    /// word's builtins (a `rem`, a compare, an `add`), where an `i64`
    /// remainder would call the translator's 64-bit helpers. Always
    /// inline: at opt-level z it was left a call in ipd, its word passed
    /// and its field returned through limbs.
    #[inline(always)]
    pub fn wrapping_from_word(w: Word) -> B32 {
        // The modulus is positive, so `rem_euclid` would only add its
        // magnitude (an `abs` of a constant, run each time) to a negative
        // remainder: add the constant itself.
        let m = Word::new(1 << 32);
        let r = w.wrapping_rem(m);
        let r = if r < Word::ZERO { r.wrapping_add(m) } else { r };
        // 0..2^32, so the cast cuts nothing.
        B32(r.to_i64() as u32)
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

    #[test]
    fn shifts_take_a_usize_count() {
        let n: usize = 31;
        assert_eq!(B32::from_u32(1).shl(n), B32::from_u32(0x8000_0000));
        assert_eq!(B32::from_u32(0x8000_0000).shr(n), B32::from_u32(1));
        // A count at the width or past it, even `usize::MAX`, shifts
        // everything out; it is never taken modulo the width.
        for n in [32, 33, 1000, usize::MAX] {
            assert_eq!(B32::from_u32(u32::MAX).shl(n), B32::from_u32(0));
            assert_eq!(B32::from_u32(u32::MAX).shr(n), B32::from_u32(0));
        }
        assert_eq!(B64::from_u64(1).shl(63usize), B64::from_u64(1 << 63));
        assert_eq!(B64::from_u64(u64::MAX).shr(64usize), B64::from_u64(0));
        assert_eq!(B32::from_u32(5).shl(0usize), B32::from_u32(5));
    }

    #[test]
    fn a_word_in_32_bits_is_checked() {
        let w = Word::new;
        assert_eq!(B32::from_word(w(0)), Some(B32::from_u32(0)));
        assert_eq!(B32::from_word(w(1)), Some(B32::from_u32(1)));
        assert_eq!(
            B32::from_word(w(i64::from(u32::MAX))),
            Some(B32::from_u32(u32::MAX))
        );
        assert_eq!(B32::from_word(w(1 << 32)), None);
        assert_eq!(B32::from_word(w(-1)), None);
        assert_eq!(B32::from_word(Word::MAX), None);
        assert_eq!(B32::from_word(Word::MIN), None);
    }

    #[test]
    fn a_word_wrapped_into_32_bits_is_modulo_2_to_the_32() {
        let m = 1i64 << 32;
        let w = Word::new;
        assert_eq!(B32::wrapping_from_word(w(0)), B32::from_u32(0));
        assert_eq!(B32::wrapping_from_word(w(m)), B32::from_u32(0));
        assert_eq!(B32::wrapping_from_word(w(m + 5)), B32::from_u32(5));
        assert_eq!(B32::wrapping_from_word(w(-1)), B32::from_u32(u32::MAX));
        assert_eq!(B32::wrapping_from_word(w(-m)), B32::from_u32(0));
        assert_eq!(B32::wrapping_from_word(w(-m - 1)), B32::from_u32(u32::MAX));
        for v in [
            Word::MAX.to_i64(),
            Word::MIN.to_i64(),
            1 << 40,
            -(1 << 40) + 7,
        ] {
            assert_eq!(
                B32::wrapping_from_word(w(v)).to_u32(),
                u32::try_from(v.rem_euclid(m)).unwrap(),
                "{v}"
            );
        }
        // Where the checked form answers, the wrapping form agrees.
        for v in [0, 1, 12345, i64::from(u32::MAX)] {
            assert_eq!(B32::from_word(w(v)), Some(B32::wrapping_from_word(w(v))));
        }
    }

    #[test]
    fn b32_widens_to_a_word_exactly() {
        for v in [0, 1, 0x8000_0000, u32::MAX] {
            assert_eq!(Word::from(B32::from_u32(v)).to_i64(), i64::from(v));
            assert_eq!(
                B32::from_word(Word::from(B32::from_u32(v))),
                Some(B32::from_u32(v))
            );
        }
    }
}
