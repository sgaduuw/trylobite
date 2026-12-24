//! Cryptography for trylobite programs, none of it our own: the
//! RustCrypto and dalek crates, audited and widely used, re-exported so
//! that a program names one library (`trycrypto::sha2::Sha256`), and
//! the kernel's random numbers beside them.
//!
//! - `sha2`: SHA-256 and SHA-512.
//! - `chacha20`, `poly1305`: the stream cipher (with the original 64-bit
//!   nonce, `ChaCha20Legacy`, which OpenSSH's chacha20-poly1305 uses)
//!   and the one-time authenticator.
//! - `x25519_dalek`: Diffie-Hellman key agreement on Curve25519.
//! - `ed25519_dalek`: Ed25519 signatures.
//! - `hmac`, `pbkdf2`: HMAC, and PBKDF2 over it, for password hashes;
//!   `password` writes and checks /etc/shadow's with them, for the
//!   Tryst programs too (lib/tryst-password.rs).
//! - `subtle`: comparisons in constant time, for authenticators.
//! - `base64ct`: Base64 in constant time, for key files.
//!
//! Their versions and checksums are locked in this crate's Cargo.lock,
//! which tools/fs.py builds every program that uses it from.
//! Randomness comes from `trystd::random`, the machine's entropy source.
#![no_std]

pub mod password;

pub use base64ct;
pub use chacha20;
pub use curve25519_dalek;
pub use ed25519_dalek;
pub use hmac;
pub use pbkdf2;
pub use poly1305;
pub use sha2;
pub use subtle;
pub use x25519_dalek;

/// 32 random bytes from the machine's entropy source: a fresh secret key.
pub fn secret() -> [u8; 32] {
    trystd::random::array()
}
