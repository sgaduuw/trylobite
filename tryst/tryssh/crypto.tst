// The cryptography, all of it crates/trycrypto's through
// lib/tryst-crypto.rs, which tools/fs.py links into a program that calls
// this: what it needs in memory, each function here gives it. Everything
// given is octets.

use trystd::net;

extern fn tst_sha256(data: [Tryte], inout out: [Tryte; 32]);
extern fn tst_hmac_sha1(key: [Tryte], data: [Tryte], inout out: [Tryte; 20]);
extern fn tst_x25519(scalar: [Tryte; 32], point: [Tryte; 32], inout out: [Tryte; 32]);
extern fn tst_ed25519_public(seed: [Tryte; 32], inout out: [Tryte; 32]);
extern fn tst_ed25519_sign(seed: [Tryte; 32], data: [Tryte], inout out: [Tryte; 64]);
extern fn tst_ed25519_verify(public: [Tryte; 32], data: [Tryte], signature: [Tryte; 64]) -> Word;
extern fn tst_chacha20(key: [Tryte; 32], nonce: [Tryte; 8], block: Word, inout data: [Tryte]);
extern fn tst_poly1305(key: [Tryte; 32], data: [Tryte], inout out: [Tryte; 16]);
extern fn tst_poly1305_verify(key: [Tryte; 32], data: [Tryte], tag: [Tryte; 16]) -> Word;
extern fn tst_base64(data: [Tryte], inout out: [Tryte]) -> Word;
extern fn tst_unbase64(text: [Tryte], inout out: [Tryte]) -> Word;

// SAFETY, of every call below: the types give each function the memory it
// takes, borrowed for the call.

pub fn sha256(data: [Tryte]) -> [Tryte; 32] {
    let mut out: [Tryte; 32] = [0; 32];
    // SAFETY: as above.
    unsafe { tst_sha256(data, inout out) };
    out
}

// HMAC-SHA1 (RFC 2104) of `data`, for the host names that OpenSSH hides in
// known_hosts, and for nothing that has to be secure.
pub fn hmac_sha1(key: [Tryte], data: [Tryte]) -> [Tryte; 20] {
    let mut out: [Tryte; 20] = [0; 20];
    // SAFETY: as above.
    unsafe { tst_hmac_sha1(key, data, inout out) };
    out
}

// X25519 (RFC 7748) of the secret `scalar` and the other side's `point`.
pub fn x25519(scalar: [Tryte; 32], point: [Tryte; 32]) -> [Tryte; 32] {
    let mut out: [Tryte; 32] = [0; 32];
    // SAFETY: as above.
    unsafe { tst_x25519(scalar, point, inout out) };
    out
}

// The point everyone starts from, 9.
pub fn x25519_public(scalar: [Tryte; 32]) -> [Tryte; 32] {
    let mut base: [Tryte; 32] = [0; 32];
    base[0] = 9;
    x25519(scalar, base)
}

// The public key of the secret `seed`.
pub fn ed25519_public(seed: [Tryte; 32]) -> [Tryte; 32] {
    let mut out: [Tryte; 32] = [0; 32];
    // SAFETY: as above.
    unsafe { tst_ed25519_public(seed, inout out) };
    out
}

pub fn ed25519_sign(seed: [Tryte; 32], data: [Tryte]) -> [Tryte; 64] {
    let mut out: [Tryte; 64] = [0; 64];
    // SAFETY: as above.
    unsafe { tst_ed25519_sign(seed, data, inout out) };
    out
}

pub fn ed25519_verify(public: [Tryte; 32], data: [Tryte], signature: [Tryte; 64]) -> bool {
    // SAFETY: as above.
    unsafe { tst_ed25519_verify(public, data, signature) == 1 }
}

// Encrypt or decrypt `data`, the stream from 64-octet block `block`.
pub fn chacha20(key: [Tryte; 32], nonce: [Tryte; 8], block: Word, inout data: [Tryte]) {
    // SAFETY: as above.
    unsafe { tst_chacha20(key, nonce, block, inout data) }
}

// The authenticator of `data` with a key used this once.
pub fn poly1305(key: [Tryte; 32], data: [Tryte]) -> [Tryte; 16] {
    let mut out: [Tryte; 16] = [0; 16];
    // SAFETY: as above.
    unsafe { tst_poly1305(key, data, inout out) };
    out
}

// Whether `tag` is that, in a time that does not say where it differs.
pub fn poly1305_verify(key: [Tryte; 32], data: [Tryte], tag: [Tryte; 16]) -> bool {
    // SAFETY: as above.
    unsafe { tst_poly1305_verify(key, data, tag) == 1 }
}

// `data` in Base64, padded.
pub fn base64(data: [Tryte]) -> Vec[Tryte] {
    let mut out = zeros((data.len() + 2) / 3 * 4);
    // SAFETY: as above.
    let n = unsafe { tst_base64(data, inout out[..]) };
    out.truncate(n);
    out
}

// What the padded Base64 `text` stands for: nothing if it is no such text.
// A tryte that is no octet is asked for here, as the Rust may not see one.
pub fn unbase64(text: [Tryte]) -> Vec[Tryte] {
    if !net::are_octets(text) {
        return Vec::new();
    }
    let mut out = zeros(text.len() / 4 * 3);
    // SAFETY: as above.
    let n = unsafe { tst_unbase64(text, inout out[..]) };
    out.truncate(n);
    out
}

fn zeros(n: Word) -> Vec[Tryte] {
    let mut out: Vec[Tryte] = Vec::new();
    for _ in 0..n {
        out.push(0);
    }
    out
}

// Make a secret all zeros once it has been used.
pub fn wipe(inout secret: [Tryte]) {
    for inout t in secret {
        t = 0;
    }
}
