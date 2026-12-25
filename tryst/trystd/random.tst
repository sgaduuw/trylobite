// Random numbers, the kernel's (docs/kernel.md, Random numbers).

use layout::SYS_RANDOM;
use sys::tst_sys;

// Fill `buf` with random bytes, 0 to 255 a tryte.
pub fn fill(inout buf: [Tryte]) {
    let mut bits = 0;
    for i in buf.indices() {
        if i % 4 == 0 {
            // SAFETY: the call names no memory.
            bits = unsafe { tst_sys(SYS_RANDOM, 0, 0, 0, 0, 0) };
        }
        buf[i] = (bits % 256) as Tryte;
        bits /= 256;
    }
}
