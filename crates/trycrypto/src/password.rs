//! Password hashes for /etc/shadow: PBKDF2 with HMAC-SHA-256 (RFC 8018),
//! from the `pbkdf2` crate, written as passlib's pbkdf2_sha256 writes
//! them, `$pbkdf2-sha256$ROUNDS$SALT$HASH`, so that the host's Python
//! (tools/fs.py, with hashlib) makes and checks the same ones. SALT and
//! HASH are Base64 without padding and with `.` for `+` (passlib's
//! "adapted" alphabet). The rounds are each hash's own, so that a later
//! default can be higher without the old hashes going bad.

use base64ct::{Base64Unpadded, Encoding};
use sha2::Sha256;
use subtle::ConstantTimeEq;

/// The scheme's mark at a hash's start.
pub const PREFIX: &str = "$pbkdf2-sha256$";
/// Rounds of a new hash.
pub const ROUNDS: u32 = 2000;
/// Bytes of a new hash's salt.
pub const SALT: usize = 16;
const KEY: usize = 32;
/// The most a hash with a salt of SALT takes: the prefix, the rounds in
/// at most 10 digits, a `$`, 22 characters of salt, a `$` and 43 of key.
pub const HASH_MAX: usize = PREFIX.len() + 10 + 1 + 22 + 1 + 43;

fn un_ab64<'a>(src: &str, buf: &'a mut [u8; 64]) -> Option<&'a [u8]> {
    let mut plain = [0u8; 88];
    let b = src.as_bytes();
    if b.len() > plain.len() {
        return None;
    }
    for (k, &c) in b.iter().enumerate() {
        plain[k] = if c == b'.' { b'+' } else { c };
    }
    let s = core::str::from_utf8(&plain[..b.len()]).ok()?;
    Base64Unpadded::decode(s, buf).ok()
}

/// The hash of `password` with salt `salt` and `rounds` rounds, put in
/// `out`: its length. No heap, since the Tryst programs that call it
/// (lib/tryst-crypto.rs) have one of their own.
pub fn hash_with(password: &[u8], salt: &[u8; SALT], rounds: u32, out: &mut [u8; HASH_MAX]) -> usize {
    let mut key = [0u8; KEY];
    pbkdf2::pbkdf2_hmac::<Sha256>(password, salt, rounds, &mut key);
    // In decimal by hand, as core::fmt is large; a u32 is at most 10 digits.
    let mut digits = [0u8; 10];
    let mut first = digits.len();
    let mut left = rounds;
    while left > 0 || first == digits.len() {
        first -= 1;
        digits[first] = b'0' + (left % 10) as u8;
        left /= 10;
    }
    let mut n = 0;
    let mut add = |part: &[u8]| {
        out[n..n + part.len()].copy_from_slice(part);
        n += part.len();
    };
    let mut buf = [0u8; 64];
    add(PREFIX.as_bytes());
    add(&digits[first..]);
    add(b"$");
    add(Base64Unpadded::encode(salt, &mut buf).unwrap_or("").as_bytes());
    add(b"$");
    add(Base64Unpadded::encode(&key, &mut buf).unwrap_or("").as_bytes());
    for c in out[PREFIX.len()..n].iter_mut().filter(|c| **c == b'+') {
        *c = b'.';
    }
    n
}

/// Whether `password` is the one `stored` was made from. Anything that
/// is not such a hash (an empty field, `*`, `!`) matches no password.
pub fn verify(password: &[u8], stored: &str) -> bool {
    let Some(rest) = stored.strip_prefix(PREFIX) else {
        return false;
    };
    let mut parts = rest.split('$');
    let (Some(rounds), Some(salt), Some(want), None) = (parts.next(), parts.next(), parts.next(), parts.next()) else {
        return false;
    };
    let Ok(rounds) = rounds.parse::<u32>() else {
        return false;
    };
    if rounds == 0 {
        return false;
    }
    let (mut sbuf, mut wbuf) = ([0u8; 64], [0u8; 64]);
    let (Some(salt), Some(want)) = (un_ab64(salt, &mut sbuf), un_ab64(want, &mut wbuf)) else {
        return false;
    };
    if want.len() != KEY {
        return false;
    }
    let mut key = [0u8; KEY];
    pbkdf2::pbkdf2_hmac::<Sha256>(password, salt, rounds, &mut key);
    key.ct_eq(want).into()
}
