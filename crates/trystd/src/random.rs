//! Random bytes for keys, from the machine's entropy source through the
//! kernel (SYS_RANDOM), as Unix's getrandom: unpredictable, unless the
//! machine runs with a fixed seed (`detrytus run --seed`), which is for
//! repeating a test, never for keys.

use trynum::B32;

use crate::sys;

/// 32 random bits, as a binary value: random bits are binary by nature.
pub fn u32() -> B32 {
    B32::from_le_bytes(array())
}

/// Fill `buf` with random bytes.
pub fn fill(buf: &mut [u8]) {
    for chunk in buf.chunks_mut(4) {
        // SYS_RANDOM's word holds 32 random bits: its value mod 2^32.
        let bits = B32::wrapping_from_word(sys::call(sys::word::SYS_RANDOM, &[])).to_le_bytes();
        chunk.copy_from_slice(&bits[..chunk.len()]);
    }
}

/// An array of random bytes: `let key: [u8; 32] = random::array();`.
pub fn array<const N: usize>() -> [u8; N] {
    let mut a = [0; N];
    fill(&mut a);
    a
}
