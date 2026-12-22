// A mode's bits, by arithmetic. A mode is a binary set (docs/
// filesystem.md: the permission bits, sticky, setgid and setuid, as Unix
// numbers them), which the Rust reads as trynum's B32 and takes apart
// with binary operators (the Rust server's lib.rs: bits, any, without).
// Tryst has no binary in the language, so bit k of a mode is the digit
// mode / 2^k % 2, and a set's union, intersection and difference are
// sums of such digits.
//
// A word no mode can be, negative or past 32 bits (only damage leaves
// one on the disk), has no bits set, as the Rust's
// `B32::from_word(mode).unwrap_or_default()` reads it.

use tryfs::layout::MODE_SETGID;
use tryfs::layout::MODE_SETUID;
use tryfs::layout::MODE_STICKY;

// 2^32: the first word past a binary set of 32 bits.
pub const TWO_32: Word = 4294967296;
// 2^3 and 2^6: a mode's group and owner classes, three bits up each.
pub const TWO_3: Word = 8;
pub const TWO_6: Word = 64;
// The bits a set has.
const BITS: Word = 32;

// 2^k for k from 0 to 32.
static TWO_TO: [Word; 33] = [
    1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768,
    65536, 131072, 262144, 524288, 1048576, 2097152, 4194304, 8388608, 16777216,
    33554432, 67108864, 134217728, 268435456, 536870912, 1073741824, 2147483648,
    4294967296,
];

// The setuid and setgid bits, which a change of hands or of contents
// takes away. Two different bits, so their sum is their union.
pub const SPECIAL: Word = MODE_SETUID + MODE_SETGID;

// `mode` as a set: itself if it is one, else the empty set.
pub fn bits(mode: Word) -> Word {
    if mode >= 0 && mode < TWO_32 { mode } else { 0 }
}

// Whether `mode` has bit `k` (0 to 31).
pub fn bit(mode: Word, k: Word) -> bool {
    bits(mode) / TWO_TO[k] % 2 == 1
}

// The bits `a` and `b` both have.
pub fn and(a: Word, b: Word) -> Word {
    let (x, y) = (bits(a), bits(b));
    let mut both = 0;
    let mut k = 0;
    // Past the smaller set's top bit neither has one in common.
    while k < BITS && TWO_TO[k] <= x.min(y) {
        if x / TWO_TO[k] % 2 == 1 && y / TWO_TO[k] % 2 == 1 {
            both += TWO_TO[k];
        }
        k += 1;
    }
    both
}

// Whether `mode` has the bit `one`, a power of two from 1 to 2^31 (a
// named bit such as MODE_SETGID): the digit mode / one % 2, in one
// division where `any` walks the bits. The same answer as `any(mode,
// one)`; the file server asks it of a mode on most calls.
//
// `one` is not checked: a set of several bits reads as some other digit
// and 0 divides by zero, and a check on every call is steps the server
// does not spend. Callers pass the named bits alone, which the test
// `the_named_bits_are_single_bits` holds to be single ones: a new bit a
// caller names goes in its list.
pub fn has_one(mode: Word, one: Word) -> bool {
    bits(mode) / one % 2 == 1
}

// `mode` less the bit `one`, as `has_one` takes it: the same as
// `without(mode, one)`.
pub fn without_one(mode: Word, one: Word) -> Word {
    if has_one(mode, one) { mode - one } else { mode }
}

// Whether `mode` has any of the bits `set`.
pub fn any(mode: Word, set: Word) -> bool {
    and(mode, set) != 0
}

// Whether `class` has every bit of `want`.
pub fn all(class: Word, want: Word) -> bool {
    and(class, want) == bits(want)
}

// `mode` less the bits `set`. A word no mode can be stays as it is: it
// has no bits to take away, so `and` finds none.
pub fn without(mode: Word, set: Word) -> Word {
    mode - and(mode, set)
}

// The bits of `mode` and of `set`: the Rust's `Word::from(bits(mode) |
// bits(set))`, so a word no mode can be gives `set`'s alone.
pub fn with(mode: Word, set: Word) -> Word {
    bits(mode) + bits(set) - and(mode, set)
}

// `mode`'s bits `k` places down: the Rust's `bits(mode).shr(k)`.
pub fn shr(mode: Word, k: Word) -> Word {
    bits(mode) / TWO_TO[k]
}

#[test]
fn a_bit_is_a_binary_digit() {
    assert(bit(5, 0));
    assert(!bit(5, 1));
    assert(bit(5, 2));
    assert(bit(MODE_SETGID, 10));
    assert(!bit(MODE_SETGID, 11));
    assert(bit(TWO_32 - 1, 31));
    // No bits: a negative word, and one past 32 bits.
    assert(!bit(-1, 0));
    assert(!bit(TWO_32 + 1, 0));
}

#[test]
fn sets_meet_join_and_part() {
    assert_eq(and(12, 10), 8);
    assert_eq(with(12, 10), 14);
    assert_eq(without(12, 10), 4);
    assert_eq(and(TWO_32 - 1, 1024), 1024);
    // The top bit, 2^31, in both.
    assert_eq(and(TWO_32 - 1, 2147483649), 2147483649);
    assert_eq(without(TWO_32 - 1, SPECIAL), TWO_32 - 1 - 3072);
    assert(any(SPECIAL, MODE_SETUID));
    assert(!any(511, SPECIAL));
    assert(all(7, 5));
    assert(!all(6, 5));
    assert_eq(shr(448, 6), 7);
    assert_eq(shr(TWO_32 - 1, 31), 1);
}

// Whether `x` is one bit, as has_one takes it: a power of two, 1 to 2^31.
fn is_single_bit(x: Word) -> bool {
    x >= 1 && x < TWO_32 && and(x, x - 1) == 0
}

#[test]
fn the_named_bits_are_single_bits() {
    let named = [MODE_SETUID, MODE_SETGID, MODE_STICKY];
    for i in 0..named.len() {
        assert(is_single_bit(named[i]));
    }
    // The check tells one from none, from several, and from no mode.
    assert(is_single_bit(1));
    assert(is_single_bit(2147483648));
    assert(!is_single_bit(0));
    assert(!is_single_bit(6));
    assert(!is_single_bit(SPECIAL));
    assert(!is_single_bit(TWO_32));
    assert(!is_single_bit(-1));
}

#[test]
fn a_single_bit_asked_alone_agrees_with_the_set_walk() {
    let modes = [0, 1, 5, 511, 512, 1024, 2048, 3072, 3583, 4095, TWO_32 - 1,
                 2147483648, 2147483649, -1, -5, TWO_32, TWO_32 + 1024];
    for k in 0..BITS {
        let one = TWO_TO[k];
        for i in 0..modes.len() {
            let m = modes[i];
            assert_eq(has_one(m, one), any(m, one));
            assert_eq(without_one(m, one), without(m, one));
        }
    }
}

#[test]
fn a_word_no_mode_can_be_has_no_bits() {
    assert_eq(bits(-1), 0);
    assert_eq(bits(TWO_32), 0);
    assert_eq(bits(TWO_32 - 1), TWO_32 - 1);
    assert(!any(-1, -1));
    assert(!any(TWO_32 + 1024, MODE_SETGID));
    assert_eq(without(-5, 1), -5);
    assert_eq(without(TWO_32 + 1, 1), TWO_32 + 1);
    assert_eq(with(-5, MODE_SETGID), MODE_SETGID);
    assert_eq(shr(-64, 6), 0);
}
