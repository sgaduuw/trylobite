//! Random bytes for keys, from the machine's entropy source through the
//! kernel (SYS_RANDOM), as Unix's getrandom: unpredictable, unless the
//! machine runs with a fixed seed (`detrytus run --seed`), which is for
//! repeating a test, never for keys.

use trynum::B32;

use crate::sys;

/// 32 random bits.
pub fn u32() -> u32 {
    sys::call(sys::SYS_RANDOM, &[]) as u32
}

/// `u32` as a binary value (#221): random bits are binary by nature.
pub fn u32_w() -> B32 {
    B32::from_u32(sys::call(sys::SYS_RANDOM, &[]) as _)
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
