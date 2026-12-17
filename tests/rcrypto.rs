//! rcrypto: known-answer checks of trycrypto's primitives, run on the
//! machine: each line is a name and the hex of what it computed, which
//! tests/test_crypto.py compares with the host's answers; and 32 bytes
//! from the kernel's random().
#![no_std]

use trynum::Word;
use trystd::prelude::*;
use trycrypto::sha2::{Digest, Sha256, Sha512};

trystd::main!(run);

fn hex(name: &str, bytes: &[u8]) {
    let mut out = io::stdout();
    let _ = out.write_all(name.as_bytes());
    let _ = out.write_all(b" ");
    for b in bytes {
        let d = b"0123456789abcdef";
        let _ = out.write_all(&[d[(b >> 4) as usize], d[(b & 15) as usize]]);
    }
    let _ = out.write_all(b"\n");
}

fn run() -> Word {
    // The curve arithmetic keeps tables of points on the stack, more than
    // the half page below a program's image.
    thread::with_stack(177_147, checks)
}

fn checks() -> Word {
    hex("sha256", &Sha256::digest(b"abc"));
    hex("sha512", &Sha512::digest(b"abc"));
    let k = [7u8; 32];
    let p = trycrypto::x25519_dalek::x25519(k, trycrypto::x25519_dalek::X25519_BASEPOINT_BYTES);
    hex("x25519", &p);
    let sk = trycrypto::ed25519_dalek::SigningKey::from_bytes(&[9u8; 32]);
    use trycrypto::ed25519_dalek::Signer;
    let sig = sk.sign(b"abc");
    hex("ed25519pub", sk.verifying_key().as_bytes());
    hex("ed25519sig", &sig.to_bytes());
    let ok = sk.verifying_key().verify_strict(b"abc", &sig).is_ok();
    hex("verify", &[ok as u8]);
    use trycrypto::chacha20::cipher::{KeyIvInit, StreamCipher};
    let mut buf = [0u8; 40];
    let mut c = trycrypto::chacha20::ChaCha20Legacy::new(&[1u8; 32].into(), &[2u8; 8].into());
    c.apply_keystream(&mut buf);
    hex("chacha", &buf);
    use trycrypto::poly1305::universal_hash::KeyInit;
    let tag = trycrypto::poly1305::Poly1305::new(&[3u8; 32].into()).compute_unpadded(b"hello world");
    hex("poly", &tag);
    hex("random", &trycrypto::secret());
    Word::ZERO
}
