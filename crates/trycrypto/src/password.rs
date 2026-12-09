//! Password hashes for /etc/shadow: PBKDF2 with HMAC-SHA-256 (RFC 8018),
//! from the `pbkdf2` crate, written as passlib's pbkdf2_sha256 writes
//! them, `$pbkdf2-sha256$ROUNDS$SALT$HASH`, so that the host's Python
//! (tools/fs.py, with hashlib) makes and checks the same ones. SALT and
//! HASH are Base64 without padding and with `.` for `+` (passlib's
//! "adapted" alphabet). The rounds are each hash's own, so that a later
//! default can be higher without the old hashes going bad.

use alloc::string::String;
use base64ct::{Base64Unpadded, Encoding};
use sha2::Sha256;
use subtle::ConstantTimeEq;

/// The scheme's mark at a hash's start.
pub const PREFIX: &str = "$pbkdf2-sha256$";
/// Rounds of a new hash.
pub const ROUNDS: u32 = 2000;
const SALT: usize = 16;
const KEY: usize = 32;

fn ab64(src: &[u8], buf: &mut [u8; 64]) -> String {
    let s = Base64Unpadded::encode(src, buf).unwrap_or("");
    s.replace('+', ".")
}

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

/// The hash of `password` with salt `salt` and `rounds` rounds.
pub fn hash_with(password: &[u8], salt: &[u8], rounds: u32) -> String {
    let mut key = [0u8; KEY];
    pbkdf2::pbkdf2_hmac::<Sha256>(password, salt, rounds, &mut key);
    let mut buf = [0u8; 64];
    let mut out = String::from(PREFIX);
    // In decimal, through trystd's Line rather than core::fmt; a u32
    // is at most 10 digits, so it is never cut.
    let mut digits = trystd::io::Line::new();
    digits.emit(rounds as usize);
    out.push_str(core::str::from_utf8(digits.as_bytes()).unwrap_or(""));
    out.push('$');
    out.push_str(&ab64(salt, &mut buf));
    out.push('$');
    out.push_str(&ab64(&key, &mut buf));
    out
}

/// A new hash of `password`: a fresh random salt, ROUNDS rounds.
pub fn hash(password: &[u8]) -> String {
    let salt: [u8; SALT] = trystd::random::array();
    hash_with(password, &salt, ROUNDS)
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
