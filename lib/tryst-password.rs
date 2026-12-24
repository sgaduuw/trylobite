//! trycrypto's password hashes for the Tryst programs, which have no
//! cryptography of their own: the Rust that tools/fs.py links into one
//! that calls it (TRYST_RUST), under the names tryst/trystd/password.tst
//! declares. It has no heap and makes no system calls.
#![no_std]

use trycrypto::password::{HASH_MAX, ROUNDS, SALT, hash_with, verify};

// What tryst/trystd/password.tst makes room for: change both together.
const _: () = assert!(SALT == 16 && HASH_MAX == 92);

/// The `n` bytes at `at`, which for none may be any address.
///
/// # Safety
/// `at` is to be the first of `n` trytes that each hold a byte, unchanged
/// while the slice is used.
unsafe fn bytes<'a>(at: *const u8, n: usize) -> &'a [u8] {
    if n == 0 {
        return &[];
    }
    // SAFETY: the caller's promise.
    unsafe { core::slice::from_raw_parts(at, n) }
}

/// Whether the password of `n` bytes at `typed` is the one the hash of `m`
/// bytes at `stored` was made from: 1 or 0.
///
/// # Safety
/// Both as `bytes` has it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tst_password_verify(typed: *const u8, n: usize, stored: *const u8, m: usize) -> usize {
    // SAFETY: the caller's promise.
    let (typed, stored) = unsafe { (bytes(typed, n), bytes(stored, m)) };
    core::str::from_utf8(stored).is_ok_and(|s| verify(typed, s)).into()
}

/// A new hash of the password of `n` bytes at `typed`, with the salt at
/// `salt`, put at `out`: its length.
///
/// # Safety
/// `typed` as `bytes` has it, `salt` the first of SALT bytes, and `out` of
/// HASH_MAX trytes that are the caller's alone.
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
