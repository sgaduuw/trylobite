//! Strings of trytes as they are, each up to ±9,841 (a code point, say),
//! not bytes: Rust's u8 would be wrong for most of them. Whole strings
//! are copied by kernel/rt.s's routine, which moves trytes
//! untouched; one tryte is read with a volatile access, which detrytus ll
//! makes a single lt (and LLVM can neither widen nor merge), so its
//! value is good for a test against 0, or for one that is a byte (load_u32).

/// Copy `n` trytes.
pub fn copy(from: *const u8, to: *mut u8, n: usize) {
    if n > 0 {
        unsafe { core::ptr::copy_nonoverlapping(from, to, n) }
    }
}

/// The tryte at `p`, to test against 0.
pub fn get(p: *const u8) -> u8 {
    unsafe { p.read_volatile() }
}
