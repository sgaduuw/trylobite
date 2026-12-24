// The Internet checksum (RFC 1071) of a run of octets, over
// builtin::bsum (isa.md 7.14), the one instruction an assembly leaf once
// gave the IP server's Rust. The pseudo-header is the caller's: sum it
// into `start`.

use u32::U32;
use u32::low;

// The checksum of `octets`, going on from the sum `start` (0, or a
// pseudo-header's), a U32 because bsum takes it modulo 2^32: the ones'
// complement of their ones'-complement sum, as 16-bit words, an odd
// last octet padded with 0, from 0 to 65,535. Over a header or message
// holding its own checksum it is 0 when that is right. A U32, as the
// field put_n writes it into.
pub fn sum(octets: [Tryte], start: U32) -> U32 {
    let mut s = builtin::bsum(start.word(), octets);
    // bsum folds to 16 bits, except over no octets, where it gives
    // `start` as it came: fold the carries back in.
    while s >= 65536 {
        s = s % 65536 + s / 65536;
    }
    U32::wrap(65535 - s)
}

// RFC 1071's sum, a pair of octets at a time, folded end-around: what
// the tests check sum against.
fn reference(octets: [Tryte], start: Word) -> Word {
    let mut s = start;
    let mut i = 0;
    while i + 1 < octets.len() {
        s += low(octets[i] as Word, 256) * 256 + low(octets[i + 1] as Word, 256);
        i += 2;
    }
    if i < octets.len() {
        s += low(octets[i] as Word, 256) * 256;
    }
    while s >= 65536 {
        s = s % 65536 + s / 65536;
    }
    65535 - s
}

#[test]
fn rfc_1071s_example() {
    // RFC 1071 section 3: 00 01 f2 03 f4 f5 f6 f7 sums to ddf2.
    let o: [Tryte; 8] = [0, 1, 242, 3, 244, 245, 246, 247];
    assert_eq(sum(o[..], U32::wrap(0)).word(), 65535 - 56818);
}

#[test]
fn a_header_holding_its_checksum_sums_to_0() {
    let mut o: [Tryte; 8] = [0, 1, 242, 3, 244, 245, 0, 0];
    let c = sum(o[..], U32::wrap(0)).word();
    o[6] = (c / 256) as Tryte;
    o[7] = (c % 256) as Tryte;
    assert_eq(sum(o[..], U32::wrap(0)).word(), 0);
}

// What the Rust server's test of that leaf checked: every length to 40
// and a frame's, at three offsets and four starts, against the reference.
#[test]
fn sum_matches_rfc_1071_at_every_length_offset_and_start() {
    let mut o: [Tryte; 1520] = [0; 1520];
    let mut seed = 791;
    for i in 0..1520 {
        seed = low(seed * 25173 + 13849, 65536);
        o[i] = (seed / 256) as Tryte;
    }
    let starts: [Word; 4] = [0, 1, 65535, 3 * 65535 + 7];
    let lengths: [Word; 46] = [
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20,
        21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39,
        40, 63, 64, 65, 1460, 1514,
    ];
    for n in lengths[..] {
        for off in 0..3 {
            for start in starts[..] {
                let piece = o[off..off + n];
                assert_eq(sum(piece, U32::wrap(start)).word(), reference(piece, start));
            }
        }
    }
}

#[test]
fn all_ones_and_all_zeros() {
    // All ones sum to 0xffff, a checksum of 0, which a fold must keep
    // rather than turn into 0; no octets at all are a checksum of 0xffff.
    let ones: [Tryte; 6] = [255; 6];
    assert_eq(sum(ones[..], U32::wrap(0)).word(), 0);
    let zeros: [Tryte; 6] = [0; 6];
    assert_eq(sum(zeros[..], U32::wrap(0)).word(), 65535);
    assert_eq(sum(zeros[..0], U32::wrap(0)).word(), 65535);
    // An empty slice folds a start past 16 bits.
    let start = 3 * 65535 + 7;
    assert_eq(sum(zeros[..0], U32::wrap(start)).word(), reference(zeros[..0], start));
}

#[test]
fn an_empty_slice_folds_a_start_twice() {
    // 131071 folds to 65536, which needs a second fold to reach 1.
    let z: [Tryte; 1] = [0];
    assert_eq(sum(z[..0], U32::wrap(131071)).word(), 65534);
    let top = 4294967295; // 2^32 - 1, the largest start
    assert_eq(sum(z[..0], U32::wrap(top)).word(), reference(z[..0], top));
}

#[test]
fn a_tryte_counts_modulo_256() {
    let a: [Tryte; 2] = [256 + 1, -1];
    let b: [Tryte; 2] = [1, 255];
    assert_eq(sum(a[..], U32::wrap(0)).word(), sum(b[..], U32::wrap(0)).word());
}

#[test]
fn a_buffer_sums_in_even_pieces_as_whole() {
    let o: [Tryte; 7] = [9, 200, 31, 4, 250, 6, 77];
    // `sum` complements, so the piece goes on from the raw bsum.
    let first = U32::wrap(builtin::bsum(0, o[..4]));
    assert_eq(sum(o[4..], first).word(), sum(o[..], U32::wrap(0)).word());
}
