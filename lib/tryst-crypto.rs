//! trycrypto's cryptography for the Tryst programs, which have none of
//! their own: the Rust that tools/fs.py links into one that calls it
//! (TRYST_RUST), under the names tryst/trystd/password.tst and
//! tryst/tryssh/crypto.tst declare. Each function is one primitive of the
//! RustCrypto and dalek crates; what a protocol makes of them is Tryst's.
//! It has no heap and makes no system calls, and a program gets only the
//! functions it calls.
#![no_std]

use trycrypto::base64ct::{Base64, Encoding};
use trycrypto::chacha20::ChaCha20Legacy;
use trycrypto::chacha20::cipher::{KeyIvInit, StreamCipher, StreamCipherSeek};
use trycrypto::ed25519_dalek::{Signature, Signer, SigningKey, VerifyingKey};
use trycrypto::hmac::{Hmac, Mac};
use trycrypto::password::{HASH_MAX, ROUNDS, SALT, hash_with, verify};
use trycrypto::poly1305::Poly1305;
use trycrypto::poly1305::universal_hash::KeyInit;
use trycrypto::sha1::Sha1;
use trycrypto::sha2::{Digest, Sha256};
use trycrypto::subtle::ConstantTimeEq;

// What tryst/trystd/password.tst makes room for: change both together.
const _: () = assert!(SALT == 16 && HASH_MAX == 92);

/// The `n` bytes at `at`, which for none may be any address.
/// SAFETY: `at` is to be the first of `n` trytes that each hold a byte,
/// unchanged while the slice is used.
unsafe fn bytes<'a>(at: *const u8, n: usize) -> &'a [u8] {
    if n == 0 {
        return &[];
    }
    // SAFETY: the caller's promise.
    unsafe { core::slice::from_raw_parts(at, n) }
}

/// The same to write, which are the caller's alone.
/// SAFETY: as `bytes`, and nothing else reaches them while the slice is used.
unsafe fn bytes_mut<'a>(at: *mut u8, n: usize) -> &'a mut [u8] {
    if n == 0 {
        return &mut [];
    }
    // SAFETY: the caller's promise.
    unsafe { core::slice::from_raw_parts_mut(at, n) }
}

// What the functions below call the pointer rule: a pointer and the length
// after it are as `bytes` or `bytes_mut` has it, and any other pointer is
// the first of as many trytes as its type says, each of which holds a byte if
// it is read and is the caller's alone if it is written.

/// Whether the password of `n` bytes at `typed` is the one the hash of `m`
/// bytes at `stored` was made from: 1 or 0.
/// SAFETY: the pointer rule above.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tst_password_verify(typed: *const u8, n: usize, stored: *const u8, m: usize) -> usize {
    // SAFETY: the caller's promise.
    let (typed, stored) = unsafe { (bytes(typed, n), bytes(stored, m)) };
    core::str::from_utf8(stored).is_ok_and(|s| verify(typed, s)).into()
}

/// A new hash of the password of `n` bytes at `typed`, with the salt at
/// `salt`, put at `out`: its length.
/// SAFETY: the pointer rule above.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tst_password_hash(
    typed: *const u8,
    n: usize,
    salt: *const [u8; SALT],
    out: *mut [u8; HASH_MAX],
) -> usize {
    // SAFETY: the caller's promise.
    unsafe { hash_with(bytes(typed, n), &*salt, ROUNDS, &mut *out) }
}

/// The SHA-256 of the `n` bytes at `data`.
/// SAFETY: the pointer rule above.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tst_sha256(data: *const u8, n: usize, out: *mut [u8; 32]) {
    // SAFETY: the caller's promise.
    unsafe { *out = Sha256::digest(bytes(data, n)).into() }
}

/// The HMAC-SHA1 of the `m` bytes at `data` with the key of `n` bytes at `key`.
/// SAFETY: the pointer rule above.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tst_hmac_sha1(key: *const u8, n: usize, data: *const u8, m: usize, out: *mut [u8; 20]) {
    // SAFETY: the caller's promise.
    let (key, data) = unsafe { (bytes(key, n), bytes(data, m)) };
    // HMAC takes a key of any length, so there is always one.
    if let Ok(mac) = <Hmac<Sha1> as KeyInit>::new_from_slice(key) {
        // SAFETY: the caller's promise.
        unsafe { *out = mac.chain_update(data).finalize().into_bytes().into() }
    }
}

/// X25519 of the secret `scalar` and the other side's `point`.
/// SAFETY: the pointer rule above.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tst_x25519(scalar: *const [u8; 32], point: *const [u8; 32], out: *mut [u8; 32]) {
    // SAFETY: the caller's promise.
    unsafe { *out = trycrypto::x25519_dalek::x25519(*scalar, *point) }
}

/// The Ed25519 public key of the secret `seed`.
/// SAFETY: the pointer rule above.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tst_ed25519_public(seed: *const [u8; 32], out: *mut [u8; 32]) {
    // SAFETY: the caller's promise.
    unsafe { *out = SigningKey::from_bytes(&*seed).verifying_key().to_bytes() }
}

/// The signature of the `n` bytes at `data` with the secret `seed`. The
/// public key it takes is worked out again, never given: with a wrong one a
/// signature gives the secret away.
/// SAFETY: the pointer rule above.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tst_ed25519_sign(seed: *const [u8; 32], data: *const u8, n: usize, out: *mut [u8; 64]) {
    // SAFETY: the caller's promise.
    unsafe { *out = SigningKey::from_bytes(&*seed).sign(bytes(data, n)).to_bytes() }
}

/// Whether `signature` is `public`'s of the `n` bytes at `data`: 1 or 0, 0
/// too for a key that is none or a weak one.
/// SAFETY: the pointer rule above.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tst_ed25519_verify(
    public: *const [u8; 32],
    data: *const u8,
    n: usize,
    signature: *const [u8; 64],
) -> usize {
    // SAFETY: the caller's promise.
    let (public, data, signature) = unsafe { (&*public, bytes(data, n), Signature::from_bytes(&*signature)) };
    VerifyingKey::from_bytes(public).is_ok_and(|k| k.verify_strict(data, &signature).is_ok()).into()
}

/// Encrypt or decrypt the `n` bytes at `data` with ChaCha20, as it was
/// first made (a nonce of 64 bits), its stream from 64-byte block `block`.
/// SAFETY: the pointer rule above.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tst_chacha20(
    key: *const [u8; 32],
    nonce: *const [u8; 8],
    block: usize,
    data: *mut u8,
    n: usize,
) {
    // SAFETY: the caller's promise.
    let (key, nonce, data) = unsafe { (*key, *nonce, bytes_mut(data, n)) };
    let mut stream = ChaCha20Legacy::new(&key.into(), &nonce.into());
    stream.seek(block * 64);
    stream.apply_keystream(data);
}

fn poly1305(key: &[u8; 32], data: &[u8]) -> [u8; 16] {
    Poly1305::new(&(*key).into()).compute_unpadded(data).into()
}

/// The Poly1305 authenticator of the `n` bytes at `data` with the
/// one-time `key`.
/// SAFETY: the pointer rule above.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tst_poly1305(key: *const [u8; 32], data: *const u8, n: usize, out: *mut [u8; 16]) {
    // SAFETY: the caller's promise.
    unsafe { *out = poly1305(&*key, bytes(data, n)) }
}

/// Whether `tag` is that authenticator, in a time that does not say where
/// it differs: 1 or 0.
/// SAFETY: the pointer rule above.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tst_poly1305_verify(
    key: *const [u8; 32],
    data: *const u8,
    n: usize,
    tag: *const [u8; 16],
) -> usize {
    // SAFETY: the caller's promise.
    let (want, tag) = unsafe { (poly1305(&*key, bytes(data, n)), &*tag) };
    bool::from(want.ct_eq(tag)).into()
}

/// The `n` bytes at `data` in Base64, padded, put in the `m` at `out`: its
/// length, or 0 if there is no room.
/// SAFETY: the pointer rule above.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tst_base64(data: *const u8, n: usize, out: *mut u8, m: usize) -> usize {
    // SAFETY: the caller's promise.
    let (data, out) = unsafe { (bytes(data, n), bytes_mut(out, m)) };
    Base64::encode(data, out).map_or(0, str::len)
}

/// What the padded Base64 of `n` bytes at `text` stands for, put in the `m`
/// at `out`: its length, or 0 if it is no such text or there is no room.
/// SAFETY: the pointer rule above.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tst_unbase64(text: *const u8, n: usize, out: *mut u8, m: usize) -> usize {
    // SAFETY: the caller's promise.
    let (text, out) = unsafe { (bytes(text, n), bytes_mut(out, m)) };
    Base64::decode(text, out).map_or(0, <[u8]>::len)
}

unsafe extern "C" {
    #[link_name = "abort"]
    safe fn raw_abort() -> !; // lib/tryst-rust.s: SYS_EXIT with RUST_PANIC
}

#[panic_handler]
fn panic(_: &core::panic::PanicInfo) -> ! {
    // Panics abort before they get here (detrytus docs/rust.md).
    raw_abort()
}
