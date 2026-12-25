//! Strings of trytes as they are, each up to ±9,841 (a code point, say),
//! not bytes: Rust's u8 would be wrong for most of them. Whole strings
//! are copied by kernel/rt.s's routine, which moves trytes
//! untouched; one tryte is read or written with a volatile access,
//! which detrytus ll makes a single lt or st (and LLVM can neither widen
//! nor merge), so it may only be tested against 0 or written back.

/// Copy `n` trytes.
pub fn copy(from: *const u8, to: *mut u8, n: usize) {
    if n > 0 {
        unsafe { core::ptr::copy_nonoverlapping(from, to, n) }
    }
}

/// The tryte at `p`, to test against 0 or store elsewhere.
pub fn get(p: *const u8) -> u8 {
    unsafe { p.read_volatile() }
}

/// Store a tryte `get` read.
pub fn put(p: *mut u8, t: u8) {
    unsafe { p.write_volatile(t) }
}
