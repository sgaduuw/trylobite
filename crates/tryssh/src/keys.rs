//! Ed25519 keys as SSH writes them (RFC 8709): the public key blob, the
//! signature blob, `ssh-ed25519 AAAA... comment` lines (authorized_keys,
//! known_hosts, a .pub file), SHA256 fingerprints, and OpenSSH's own
//! private key file, `openssh-key-v1`, unencrypted (OpenSSH's PROTOCOL.key).
//! The signing and the arithmetic are ed25519-dalek's.

use alloc::string::String;
use alloc::vec;
use alloc::vec::Vec;
use trycrypto::base64ct::{Base64, Base64Unpadded, Encoding};
use trycrypto::ed25519_dalek::{Signature, Signer};
pub use trycrypto::ed25519_dalek::{SigningKey, VerifyingKey};
use trycrypto::sha2::{Digest, Sha256};
use trynum::B32;
use trystd::io;

use crate::wire::{MALFORMED, Reader, Writer};

pub const ED25519: &[u8] = b"ssh-ed25519";

const BAD_KEY: io::Error = io::Error::new(io::ErrorKind::InvalidData, "not an ssh-ed25519 key");
const ENCRYPTED: io::Error =
    io::Error::new(io::ErrorKind::Unsupported, "key is encrypted with a passphrase (not supported)");
const PEM_BEGIN: &str = "-----BEGIN OPENSSH PRIVATE KEY-----";
const PEM_END: &str = "-----END OPENSSH PRIVATE KEY-----";
const MAGIC: &[u8] = b"openssh-key-v1\0";

/// A public key's blob: string "ssh-ed25519", string the 32 bytes.
pub fn public_blob(key: &VerifyingKey) -> Vec<u8> {
    let mut w = Writer::new();
    w.string(ED25519).string(key.as_bytes());
    w.0
}

/// The key a public key blob holds.
pub fn parse_public_blob(blob: &[u8]) -> io::Result<VerifyingKey> {
    let mut r = Reader::new(blob);
    if r.string()? != ED25519 {
        return Err(BAD_KEY);
    }
    let bytes: [u8; 32] = r.fixed()?;
    VerifyingKey::from_bytes(&bytes).map_err(|_| BAD_KEY)
}

/// `message` signed, as a signature blob: string "ssh-ed25519", string
/// the 64 bytes.
pub fn sign(key: &SigningKey, message: &[u8]) -> Vec<u8> {
    let sig = key.sign(message);
    let mut w = Writer::new();
    w.string(ED25519).string(&sig.to_bytes());
    w.0
}

/// Whether `blob` is `key`'s signature of `message`.
pub fn verify(key: &VerifyingKey, message: &[u8], blob: &[u8]) -> bool {
    let mut r = Reader::new(blob);
    let (Ok(ED25519), Ok(bytes)) = (r.string(), r.fixed::<64>()) else {
        return false;
    };
    key.verify_strict(message, &Signature::from_bytes(&bytes)).is_ok()
}

/// A key's fingerprint as OpenSSH prints it: `SHA256:` and the hash of
/// its blob in Base64 without padding.
pub fn fingerprint(key: &VerifyingKey) -> String {
    let hash = Sha256::digest(public_blob(key));
    let mut out = String::from("SHA256:");
    out.push_str(&base64(&hash, false));
    out
}

/// `bytes` in Base64, padded or not.
pub fn base64(bytes: &[u8], padded: bool) -> String {
    let mut buf = vec![0u8; bytes.len().div_ceil(3) * 4];
    let text = if padded {
        Base64::encode(bytes, &mut buf)
    } else {
        Base64Unpadded::encode(bytes, &mut buf)
    };
    String::from(text.unwrap_or(""))
}

fn unbase64(text: &[u8]) -> io::Result<Vec<u8>> {
    let mut buf = vec![0u8; text.len() / 4 * 3 + 3];
    let n = Base64::decode(text, &mut buf).map_err(|_| MALFORMED)?.len();
    buf.truncate(n);
    Ok(buf)
}

/// A public key line: `ssh-ed25519 AAAA... comment`.
pub fn public_line(key: &VerifyingKey, comment: &str) -> String {
    let mut line = String::from("ssh-ed25519 ");
    line.push_str(&base64(&public_blob(key), true));
    if !comment.is_empty() {
        line.push(' ');
        line.push_str(comment);
    }
    line
}

/// The ssh-ed25519 keys of a file of public key lines (authorized_keys,
/// known_hosts, .pub), each with the words before its type (a
/// known_hosts line's host names; none in an authorized_keys line
/// without options). Blank lines, comments and other key types are
/// passed over.
pub fn public_keys(text: &[u8]) -> Vec<(Vec<u8>, VerifyingKey)> {
    let mut keys = Vec::new();
    for line in text.split(|&b| b == b'\n') {
        let line = line.strip_suffix(b"\r").unwrap_or(line);
        if line.trim_ascii_start().starts_with(b"#") {
            continue;
        }
        let words: Vec<&[u8]> = line.split(|&b| b == b' ' || b == b'\t').filter(|w| !w.is_empty()).collect();
        let Some(at) = words.iter().position(|&w| w == ED25519) else {
            continue;
        };
        let Some(Ok(blob)) = words.get(at + 1).map(|w| unbase64(w)) else {
            continue;
        };
        if let Ok(key) = parse_public_blob(&blob) {
            keys.push((words[..at].join(&b' '), key));
        }
    }
    keys
}

/// An Ed25519 private key file in OpenSSH's format, unencrypted, as
/// `ssh-keygen -t ed25519 -N ''` writes it: the key and its comment.
pub fn read_private(text: &[u8]) -> io::Result<(SigningKey, String)> {
    let text = core::str::from_utf8(text).map_err(|_| MALFORMED)?;
    let begin = text.find(PEM_BEGIN).ok_or(BAD_KEY)?;
    let end = text.find(PEM_END).ok_or(BAD_KEY)?;
    let body: Vec<u8> = text[begin + PEM_BEGIN.len()..end].bytes().filter(|b| !b.is_ascii_whitespace()).collect();
    let data = unbase64(&body)?;
    let rest = data.strip_prefix(MAGIC).ok_or(BAD_KEY)?;
    let mut r = Reader::new(rest);
    let (cipher, kdf, _options) = (r.string()?, r.string()?, r.string()?);
    if cipher != b"none" || kdf != b"none" {
        return Err(ENCRYPTED);
    }
    if r.u32()? != B32::from_u32(1) {
        return Err(BAD_KEY);
    }
    let public = parse_public_blob(r.string()?)?;
    let mut p = Reader::new(r.string()?);
    if p.u32()? != p.u32()? || p.string()? != ED25519 {
        return Err(BAD_KEY);
    }
    let public_again: [u8; 32] = p.fixed()?;
    let pair: [u8; 64] = p.fixed()?;
    let comment = String::from_utf8_lossy(p.string()?).into_owned();
    let seed: [u8; 32] = pair[..32].try_into().map_err(|_| BAD_KEY)?;
    let key = SigningKey::from_bytes(&seed);
    let derived = key.verifying_key();
    if derived != public || derived.as_bytes() != &public_again || &pair[32..] != derived.as_bytes() {
        return Err(BAD_KEY);
    }
    Ok((key, comment))
}

/// `key` as an OpenSSH private key file, unencrypted, which OpenSSH's
/// own ssh reads.
pub fn write_private(key: &SigningKey, comment: &str) -> String {
    let public = key.verifying_key();
    let check = trystd::random::u32_w();
    let mut pair = [0u8; 64];
    pair[..32].copy_from_slice(&key.to_bytes());
    pair[32..].copy_from_slice(public.as_bytes());
    let mut private = Writer::new();
    private.u32(check).u32(check).string(ED25519).string(public.as_bytes()).string(&pair).string(comment.as_bytes());
    let mut pad = 1u8;
    while private.0.len() % 8 != 0 {
        private.byte(pad);
        pad += 1;
    }
    let mut w = Writer::new();
    w.raw(MAGIC).string(b"none").string(b"none").string(b"").u32(B32::from_u32(1));
    w.string(&public_blob(&public)).string(&private.0);
    let body = base64(&w.0, true);
    let mut out = String::from(PEM_BEGIN);
    out.push('\n');
    for chunk in body.as_bytes().chunks(70) {
        out.push_str(core::str::from_utf8(chunk).unwrap_or(""));
        out.push('\n');
    }
    out.push_str(PEM_END);
    out.push('\n');
    pair.fill(0);
    private.0.fill(0);
    out
}

/// A new key from the machine's entropy source.
pub fn generate() -> SigningKey {
    let mut seed = trycrypto::secret();
    let key = SigningKey::from_bytes(&seed);
    seed.fill(0);
    key
}
