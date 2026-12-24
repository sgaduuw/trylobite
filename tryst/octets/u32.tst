// A 32-bit value: a header field of up to four octets, a sequence number,
// an address. A Word holds 2^32 easily, so it is a Word from 0 to 2^32 - 1
// in a struct, with no operators: a sequence number is never added with a
// bare `+`, which would leave the range instead of wrapping.

// 2^32, the number of values.
pub const SIZE: Word = 4294967296;

#[derive(Copy, Clone, Eq)]
pub struct U32 {
    value: Word, // 0 to SIZE - 1, which every way of making one keeps
}

// v modulo m, from 0 to m - 1 for a positive m. Tryst's `%` is the ISA's
// rem, whose result takes the dividend's sign (isa.md 7.1), so a negative
// v gives a negative remainder that needs m added.
pub fn low(v: Word, m: Word) -> Word {
    let r = v % m;
    if r < 0 { r + m } else { r }
}

impl U32 {
    // v, when it is from 0 to 2^32 - 1.
    pub fn new(v: Word) -> Option[U32] {
        if v >= 0 && v < SIZE { Some(U32 { value: v }) } else { None }
    }

    // v modulo 2^32: what the Rust's wrapping_from_word gave.
    pub fn wrap(v: Word) -> U32 {
        U32 { value: low(v, SIZE) }
    }

    pub fn word(self) -> Word {
        self.value
    }

    pub fn wrapping_add(self, b: U32) -> U32 {
        U32::wrap(self.value + b.value)
    }

    // Negative when b is the larger before it wraps: low() takes care.
    pub fn wrapping_sub(self, b: U32) -> U32 {
        U32::wrap(self.value - b.value)
    }
}

#[test]
fn new_takes_only_what_fits() {
    assert_eq(U32::new(0).unwrap().word(), 0);
    assert_eq(U32::new(SIZE - 1).unwrap().word(), SIZE - 1);
    assert(U32::new(SIZE).is_none());
    assert(U32::new(-1).is_none());
}

#[test]
fn wrap_brings_any_word_into_range() {
    assert_eq(U32::wrap(SIZE).word(), 0);
    assert_eq(U32::wrap(SIZE + 5).word(), 5);
    assert_eq(U32::wrap(-1).word(), SIZE - 1);
    assert_eq(U32::wrap(-SIZE).word(), 0);
    assert_eq(U32::wrap(-SIZE - 3).word(), SIZE - 3);
}

#[test]
fn add_wraps_at_the_top() {
    let top = U32::wrap(SIZE - 1);
    let one = U32::wrap(1);
    assert_eq(top.wrapping_add(one).word(), 0);
    assert_eq(top.wrapping_add(top).word(), SIZE - 2);
    assert_eq(one.wrapping_add(one).word(), 2);
}

#[test]
fn sub_wraps_at_zero_and_never_goes_negative() {
    let nil = U32::wrap(0);
    let one = U32::wrap(1);
    let top = U32::wrap(SIZE - 1);
    assert_eq(nil.wrapping_sub(one).word(), SIZE - 1);
    assert_eq(one.wrapping_sub(top).word(), 2);
    assert_eq(top.wrapping_sub(nil).word(), SIZE - 1);
    assert_eq(top.wrapping_sub(top).word(), 0);
    // The round trip: a - b + b is a, on both sides of the wrap.
    assert(one.wrapping_sub(top).wrapping_add(top) == one);
    assert(top.wrapping_sub(one).wrapping_add(one) == top);
}
