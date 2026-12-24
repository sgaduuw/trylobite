// Header fields: an octet, and fields of 1 to 4 octets most significant
// first, as every Ethernet, IP, UDP and TCP header keeps them. The IP
// server's Rust once read them with Frame::get_n and put_n over an
// assembly leaf of bldn, bldnh, bstn and bstnh (isa.md 7.8); these are
// plain Tryst, a tryte at a time.
// Indexing is checked, so a field past the slice's end panics: the caller
// checks a frame's length before it reads its headers.

use u32::U32;
use u32::low;

// Octet `at`, as the tryte holds it: as bldn, nothing checks that it is
// from 0 to 255, since a device puts only octets there.
pub fn get(octets: [Tryte], at: Word) -> Word {
    octets[at] as Word
}

// Make octet `at` the low eight bits of v.
pub fn put(inout octets: [Tryte], at: Word, v: Word) {
    octets[at] = low(v, 256) as Tryte;
}

// A field is 1 to 4 octets: more would not fit a U32.
fn width(n: Word) {
    if n < 1 || n > 4 {
        panic("octets: a field is 1 to 4 octets");
    }
}

// The n octets at `at`, 1 to 4, most significant first.
pub fn get_n(octets: [Tryte], at: Word, n: Word) -> U32 {
    width(n);
    let mut v = 0;
    for i in at..at + n {
        v = v * 256 + get(octets, i);
    }
    U32::wrap(v) // in range already for octets; a stray tryte wraps
}

// Write the low n octets of v at `at`, 1 to 4, most significant first:
// the bits above the field's are dropped, as Frame::put_n dropped them.
pub fn put_n(inout octets: [Tryte], at: Word, v: U32, n: Word) {
    width(n);
    let mut rest = v.word();
    let mut i = at + n;
    while i > at {
        i -= 1;
        put(inout octets, i, rest);
        rest = rest / 256;
    }
}

// The next of a sequence of pseudo-random octets, from 0 to 255, for the
// tests: a linear congruential step modulo 2^16.
fn next(inout seed: Word) -> Word {
    seed = low(seed * 25173 + 13849, 65536);
    seed / 256
}

#[test]
fn get_n_reads_most_significant_first() {
    let o: [Tryte; 6] = [0, 1, 2, 3, 4, 255];
    assert_eq(get_n(o[..], 0, 4).word(), 66051); // 0x00010203
    assert_eq(get_n(o[..], 1, 4).word(), 16909060); // 0x01020304
    assert_eq(get_n(o[..], 2, 4).word(), 33752319); // 0x020304ff
    assert_eq(get_n(o[..], 3, 3).word(), 197887); // 0x0304ff
    assert_eq(get_n(o[..], 4, 2).word(), 1279); // 0x04ff
    assert_eq(get_n(o[..], 5, 1).word(), 255);
}

#[test]
fn get_n_reads_the_largest_field() {
    let o: [Tryte; 4] = [255, 255, 255, 255];
    assert_eq(get_n(o[..], 0, 4).word(), 4294967295);
}

// What the Rust server's test of that leaf checked: at every offset and
// width, a field written reads back, and nothing outside it changes.
#[test]
fn put_n_writes_the_low_octets_and_nothing_else() {
    let mut o: [Tryte; 64] = [0; 64];
    let mut seed = 793;
    for i in 0..64 {
        o[i] = next(inout seed) as Tryte;
    }
    let values: [Word; 4] = [0, 4294967295, 2864434397, 305419896];
    for n in 1..5 {
        for at in 5..14 {
            for k in 0..4 {
                let before = o;
                let v = U32::wrap(values[k]);
                put_n(inout o[..], at, v, n);
                // The field reads back as v's low n octets.
                let mut m = 1;
                for _ in 0..n {
                    m = m * 256;
                }
                assert_eq(get_n(o[..], at, n).word(), values[k] % m);
                // Nothing else changed.
                for j in 0..64 {
                    if j < at || j >= at + n {
                        assert_eq(o[j], before[j]);
                    }
                }
            }
        }
    }
}

#[test]
fn every_two_octet_field_round_trips() {
    let mut o: [Tryte; 4] = [7, 0, 0, 9];
    for v in 0..65536 {
        put_n(inout o[..], 1, U32::wrap(v), 2);
        assert_eq(get_n(o[..], 1, 2).word(), v);
    }
    assert_eq(o[0], 7);
    assert_eq(o[3], 9);
}

#[test]
fn put_takes_the_low_eight_bits() {
    let mut o: [Tryte; 1] = [0];
    put(inout o[..], 0, 256 + 17);
    assert_eq(get(o[..], 0), 17);
    put(inout o[..], 0, -1);
    assert_eq(get(o[..], 0), 255);
}
