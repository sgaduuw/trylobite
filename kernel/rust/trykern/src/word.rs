//! Words: what the machine moves, 27 trits, and what Rust cannot name.
//! A word is an i64 on the Rust side (detrytus docs/rust.md, "Words and
//! the machine"), and the builtins below are single instructions.

/// A machine word's value, ±(3^27 − 1)/2 at most.
pub type Word = i64;

unsafe extern "C" {
    #[link_name = "detrytus.lw"]
    fn lw(p: *const u8) -> Word;
    #[link_name = "detrytus.csrr"]
    fn csrr(csr: i32) -> Word;
}

/// A fresh random word, the `entropy` CSR (detrytus platform.md, The
/// entropy source).
const CSR_ENTROPY: i32 = -2187;

/// The word at kernel address `at`, which must be aligned. Every kernel
/// address is within ±2^31 (include/layout.s, MEM_MAX), so an i32 keeps it.
pub fn load(at: Word) -> Word {
    // SAFETY: the caller's address is of a word of the kernel's or a device's.
    unsafe { lw(at as i32 as isize as *const u8) }
}

/// The CSR numbered `n` (detrytus isa.md 8.2).
pub fn csr(n: i32) -> Word {
    // SAFETY: reading a CSR changes no memory.
    unsafe { csrr(n) }
}

/// A random word from the hardware, every value as likely as any other
/// (unless the machine runs with a fixed seed, `detrytus run --seed`).
pub fn entropy() -> Word {
    csr(CSR_ENTROPY)
}
