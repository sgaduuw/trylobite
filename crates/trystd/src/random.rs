//! Random bytes for keys, from the machine's entropy source through the
//! kernel (SYS_RANDOM), as Unix's getrandom: unpredictable, unless the
//! machine runs with a fixed seed (`detrytus run --seed`), which is for
//! repeating a test, never for keys.

use crate::sys;

/// 32 random bits.
pub fn u32() -> u32 {
    sys::call(sys::SYS_RANDOM, &[]) as u32
}

/// Fill `buf` with random bytes.
pub fn fill(buf: &mut [u8]) {
    for chunk in buf.chunks_mut(4) {
        let bits = u32().to_le_bytes();
        chunk.copy_from_slice(&bits[..chunk.len()]);
    }
}

/// An array of random bytes: `let key: [u8; 32] = random::array();`.
pub fn array<const N: usize>() -> [u8; N] {
    let mut a = [0; N];
    fill(&mut a);
    a
}
