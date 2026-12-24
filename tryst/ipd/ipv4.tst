// IPv4's numbers: where a header's fields are, the header of a packet
// sent, the hop toward an address, the identification's count and the
// pseudo-header's sum, as the assembly server's ip_iphead, ip_route and
// ip_pseudo had them. ip.tst sends and receives with them; they are a
// module of their own, under ip, because they need nothing of the server,
// so tests.tst reaches them without one (ip.tst names `Server`, which
// only lib.tst, the section's root, has).
//
// The Rust's B32 shifts and masks are builtin::bsh and builtin::band,
// the binary operations (isa.md 7.6): Tryst's own `>>` and `&` work on
// trits.

use frame::DST;
use frame::HDR;
use frame::Mac;
use frame::SRC;
use frame::TYPE;
use frame::T_IP;
use frame::field;
use frame::octet;
use octets::u32::U32;

// An IPv4 header after the Ethernet header: version and length,
pub const VHL: Word = HDR;
pub const TOS: Word = 15;
pub const TOTAL: Word = 16;
pub const IDENT: Word = 18;
pub const FRAG: Word = 20;
pub const TTLAT: Word = 22;
pub const PROTO: Word = 23;
pub const CSUM: Word = 24;
pub const ISRC: Word = 26;
pub const IDST: Word = 30;
// past a header without options, where what one carries starts.
pub const IHDR: Word = 34;

pub const TTL: Word = 64;

// The low 16 bits: the identification counts modulo 2^16.
pub const LOW16: Word = 65535;

// The hop on the way to `addr` from `ours`, whose network is its first
// `prefix` bits, by `gateway` off it (0 for none): `addr` itself if it is
// on our network, else the gateway; None if there is none.
pub fn hop(addr: U32, ours: U32, prefix: Word, gateway: U32) -> Option[U32] {
    // The bits of the host part: prefix is 0 to 32 (config checks it), and
    // a shift of 32 leaves 0 of a 32-bit value, so a prefix of 0 puts
    // every address here.
    let host = 32 - prefix;
    if builtin::bsh(addr.word(), -host) == builtin::bsh(ours.word(), -host) {
        Some(addr)
    } else if gateway != field(0) {
        Some(gateway)
    } else {
        None
    }
}

// The identification after `ident`, modulo 2^16.
pub fn next_ident(ident: U32) -> U32 {
    U32::wrap(builtin::band(ident.wrapping_add(field(1)).word(), LOW16))
}

// The sum of the pseudo-header of a UDP datagram or TCP segment of
// protocol `proto`, `len` octets long, between addresses `a` and `b`,
// for `Frame::sum` to start from (the assembly server's ip_pseudo).
pub fn pseudo(a: U32, b: U32, proto: Word, len: Word) -> U32 {
    // Six numbers below 2^16 and a length: no sum reaches 2^32.
    let halves = U32::wrap(builtin::bsh(a.word(), -16))
        .wrapping_add(U32::wrap(builtin::band(a.word(), LOW16)))
        .wrapping_add(U32::wrap(builtin::bsh(b.word(), -16)))
        .wrapping_add(U32::wrap(builtin::band(b.word(), LOW16)));
    halves.wrapping_add(octet(proto)).wrapping_add(field(len))
}

// Write the Ethernet and IPv4 headers, without options, into the first
// IHDR octets of `o`: a packet from `us` at address `src` to `dst` at
// Ethernet address `to`, numbered `ident`, of protocol `proto`, carrying
// the `len` octets that follow the header.
pub fn header(inout o: [Tryte], to: Mac, us: Mac, src: U32, dst: U32, ident: U32, proto: Word, len: Word) {
    octets::field::put_n(inout o, DST, to.hi, 3);
    octets::field::put_n(inout o, DST + 3, to.lo, 3);
    octets::field::put_n(inout o, SRC, us.hi, 3);
    octets::field::put_n(inout o, SRC + 3, us.lo, 3);
    octets::field::put_n(inout o, TYPE, field(T_IP), 2);
    octets::field::put(inout o, VHL, 0x45); // version 4, five words long
    octets::field::put(inout o, TOS, 0);
    octets::field::put_n(inout o, TOTAL, field(IHDR - HDR + len), 2);
    octets::field::put_n(inout o, IDENT, ident, 2);
    octets::field::put_n(inout o, FRAG, field(0), 2);
    octets::field::put(inout o, TTLAT, TTL);
    octets::field::put(inout o, PROTO, proto);
    octets::field::put_n(inout o, CSUM, field(0), 2);
    octets::field::put_n(inout o, ISRC, src, 4);
    octets::field::put_n(inout o, IDST, dst, 4);
    let sum = octets::sum::sum(o[HDR..IHDR], field(0));
    octets::field::put_n(inout o, CSUM, sum, 2);
}

fn addr(a: Word, b: Word, c: Word, d: Word) -> U32 {
    U32::wrap(((a * 256 + b) * 256 + c) * 256 + d)
}

#[test]
fn hop_at_prefix_24() {
    let ours = addr(10, 0, 0, 2);
    let gw = addr(10, 0, 0, 1);
    // On our network: itself, at either end of it.
    assert(hop(addr(10, 0, 0, 9), ours, 24, gw).unwrap() == addr(10, 0, 0, 9));
    assert(hop(addr(10, 0, 0, 0), ours, 24, gw).unwrap() == addr(10, 0, 0, 0));
    assert(hop(addr(10, 0, 0, 255), ours, 24, gw).unwrap() == addr(10, 0, 0, 255));
    // Off it, by a bit just above the prefix or the top one: the gateway.
    assert(hop(addr(10, 0, 1, 9), ours, 24, gw).unwrap() == gw);
    assert(hop(addr(138, 0, 0, 9), ours, 24, gw).unwrap() == gw);
    // ... or none, with no gateway.
    assert(hop(addr(10, 0, 1, 9), ours, 24, field(0)).is_none());
}

#[test]
fn hop_at_prefix_32() {
    let ours = addr(10, 0, 0, 2);
    let gw = addr(10, 0, 0, 1);
    // Only our own address is on the network.
    assert(hop(ours, ours, 32, gw).unwrap() == ours);
    assert(hop(addr(10, 0, 0, 3), ours, 32, gw).unwrap() == gw);
    assert(hop(addr(10, 0, 0, 3), ours, 32, field(0)).is_none());
}

#[test]
fn hop_at_prefix_0() {
    // Every address is on the network, the gateway never used.
    let ours = addr(10, 0, 0, 2);
    let gw = addr(10, 0, 0, 1);
    assert(hop(addr(255, 255, 255, 255), ours, 0, gw).unwrap() == addr(255, 255, 255, 255));
    assert(hop(addr(192, 168, 1, 1), ours, 0, field(0)).unwrap() == addr(192, 168, 1, 1));
    assert(hop(field(0), ours, 0, gw).unwrap() == field(0));
}

// The identification counts on by one and wraps below 2^16.
#[test]
fn ident_wraps_below_2_16() {
    assert_eq(next_ident(field(0)).word(), 1);
    assert_eq(next_ident(field(65534)).word(), 65535);
    assert_eq(next_ident(field(65535)).word(), 0);
}

// Sums worked by hand: the four halves of the addresses, the protocol and
// the length.
#[test]
fn pseudo_adds_halves_protocol_and_length() {
    // 10.0.0.2 and 10.0.0.1: 0x0a00 + 0x0002 + 0x0a00 + 0x0001 = 0x1403,
    // then UDP 17 and 20 octets.
    assert_eq(pseudo(addr(10, 0, 0, 2), addr(10, 0, 0, 1), 17, 20).word(), 5123 + 17 + 20);
    // The largest halves: 4 x 65535 = 262140, then TCP 6 and 1480.
    let top = U32::wrap(4294967295);
    assert_eq(pseudo(top, top, 6, 1480).word(), 262140 + 6 + 1480);
    // 192.168.1.1 to 0.0.0.0: 0xc0a8 + 0x0101, nothing else.
    assert_eq(pseudo(addr(192, 168, 1, 1), field(0), 0, 0).word(), 49320 + 257);
    // Each half by itself, so that a half dropped or misread shows.
    assert_eq(pseudo(addr(1, 2, 0, 0), field(0), 0, 0).word(), 258);
    assert_eq(pseudo(addr(0, 0, 1, 2), field(0), 0, 0).word(), 258);
    assert_eq(pseudo(field(0), addr(3, 4, 0, 0), 0, 0).word(), 772);
    assert_eq(pseudo(field(0), addr(0, 0, 3, 4), 0, 0).word(), 772);
}

// The header head() writes, field by field, and its checksum.
#[test]
fn header_lays_out_every_field() {
    let mut o: [Tryte; 40] = [99; 40];
    let to = Mac { hi: U32::wrap(0x010203), lo: U32::wrap(0x040506) };
    let us = Mac { hi: U32::wrap(0x0a0b0c), lo: U32::wrap(0x0d0e0f) };
    header(inout o[..], to, us, addr(10, 0, 0, 2), addr(192, 168, 1, 7), U32::wrap(0x1234), 17, 100);
    let want: [Word; 34] = [
        1, 2, 3, 4, 5, 6, // to
        10, 11, 12, 13, 14, 15, // us
        8, 0, // IPv4
        0x45, 0, // version and length, no type of service
        0, 120, // 20 octets of header and 100
        0x12, 0x34, // the identification
        0, 0, // not fragmented
        64, 17, // TTL and protocol
        0, 0, // the checksum, below
        10, 0, 0, 2,
        192, 168, 1, 7,
    ];
    for i in 0..IHDR {
        if i != CSUM && i != CSUM + 1 {
            assert_eq(o[i] as Word, want[i]);
        }
    }
    // The 20 header octets as 16-bit words: 4500 0078 1234 0000 4011
    // 0a00 0002 c0a8 0107 sum to 0x1636e, which folds to 0x636f, so the
    // checksum is ffff - 636f = 9c90.
    assert_eq(o[CSUM] as Word, 0x9c);
    assert_eq(o[CSUM + 1] as Word, 0x90);
    assert_eq(octets::sum::sum(o[HDR..IHDR], field(0)).word(), 0);
    // Nothing past the header is touched.
    assert(o[IHDR] == 99 && o[39] == 99);
}
