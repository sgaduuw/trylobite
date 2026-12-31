// tstcrypto: known answers of tryst/tryssh's cryptography, which
// lib/tryst-crypto.rs has of trycrypto, run on the machine: each line is a
// name and the hex of what it computed, or what a check gave, which
// tests/test_crypto.py compares with the host's answers.

use trystd::random;
use tryssh::crypto;
use tryssh::wire;
use tryssh::wire::Message;

fn hex(name: [Tryte], octets: [Tryte]) {
    print("{} ", name);
    for t in octets {
        // What is no octet shows as such.
        if t < 0 || t > 255 {
            print("({})", t as Word);
            continue;
        }
        let digits = "0123456789abcdef";
        let (high, low) = (t as Word / 16, t as Word % 16);
        print("{}{}", digits[high..high + 1], digits[low..low + 1]);
    }
    println("");
}

pub fn run(argc: Word, argv: Word) -> Word {
    hex("sha256", crypto::sha256("abc")[..]);
    hex("nothing", crypto::sha256("")[..]);
    hex("hmacsha1", crypto::hmac_sha1("key", "abc")[..]);
    hex("x25519", crypto::x25519_public([7; 32])[..]);

    let seed: [Tryte; 32] = [9; 32];
    let public = crypto::ed25519_public(seed);
    let mut signature = crypto::ed25519_sign(seed, "abc");
    hex("ed25519pub", public[..]);
    hex("ed25519sig", signature[..]);
    println("verify {}", crypto::ed25519_verify(public, "abc", signature));
    println("otherdata {}", crypto::ed25519_verify(public, "abd", signature));
    signature[40] = (signature[40] as Word + 1) as Tryte % 256;
    println("othersig {}", crypto::ed25519_verify(public, "abc", signature));
    // The point at infinity: a key of low order, which signs anything.
    let mut weak: [Tryte; 32] = [0; 32];
    weak[0] = 1;
    let mut anything: [Tryte; 64] = [0; 64];
    anything[0] = 1;
    println("weak {}", crypto::ed25519_verify(weak, "abc", anything));

    let mut stream: [Tryte; 104] = [0; 104];
    crypto::chacha20([1; 32], [2; 8], 0, inout stream[..]);
    hex("chacha", stream[..40]);
    let mut second: [Tryte; 40] = [0; 40];
    crypto::chacha20([1; 32], [2; 8], 1, inout second[..]);
    println("block {}", second[..].same(stream[64..]));

    let mut tag = crypto::poly1305([3; 32], "hello world");
    hex("poly", tag[..]);
    println("tag {}", crypto::poly1305_verify([3; 32], "hello world", tag));
    tag[15] = tag[15] % 255 + 1;
    println("othertag {}", crypto::poly1305_verify([3; 32], "hello world", tag));

    println("base64 {}", crypto::base64("any carnal pleas")[..]);
    println("unbase64 {}", crypto::unbase64("YW55IGNhcm5hbCBwbGVhcw==")[..]);
    println("badbase64 {}", crypto::unbase64("YW55IGNhcm5hbCBwbGVhcw").len());

    // mpints: RFC 4251's own examples, and one with zeros to drop.
    let mut m = Message::new();
    m.mpint([0 as Tryte][..]);
    m.mpint([0 as Tryte, 0, 0x7f][..]);
    m.mpint([0x80 as Tryte][..]);
    hex("mpint", m.octets[..]);
    hex("octets", wire::as_octets("aé€")[..]);

    let mut random: [Tryte; 32] = [0; 32];
    random::fill(inout random[..]);
    hex("random", random[..]);
    0
}
