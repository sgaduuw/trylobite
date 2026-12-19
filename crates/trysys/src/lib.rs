//! trysys: the system calls of trylobite's Rust, in whole words (#241).
//!
//! Every call goes through one entry, `syscall` in lib/rust-sys.s, which
//! takes the call's number and arguments as six words at `tp` and leaves
//! a0 to a5 there. Rust stores and loads them with detrytus' word
//! builtins, so nothing is cut to 32 bits on the way, and a call a
//! caught signal cut short is made again before it comes back here. The
//! servers (fsd, ipd) and trystd share this crate; each server's start
//! code points `tp` at six words of its own before its first call.
//!
//! `read`, `write` and `brk` are entries of their own, in registers:
//! their arguments each fit 32 bits, and reads and writes are the hot
//! path (#223, PR 8b).

#![no_std]

use trynum::Word;

mod layout {
    #![allow(dead_code)]
    include!(concat!(env!("OUT_DIR"), "/layout.rs"));
}

use layout::word::SYS_EXIT;

unsafe extern "C" {
    /// The call the six words at `tp` name; it leaves a0 to a5 there.
    fn syscall();
    /// `tp`: this thread's six words.
    fn rt_words() -> *mut u8;
    #[link_name = "abort"]
    fn raw_abort() -> !;
    // ABI: detrytus docs/rust.md declares these over `i64`. `Word` is
    // `repr(transparent)` over its `i64`, so rustc lowers these to the
    // same LLVM signature and the translator sees no difference; a word
    // loaded is in a word's range, as `Word` requires.
    #[link_name = "detrytus.lw"]
    fn lw(p: *const u8) -> Word;
    #[link_name = "detrytus.sw"]
    fn sw(p: *mut u8, w: Word);
}

/// System call `n` with up to five arguments, the rest 0: its a0. Not
/// inlined: a caller carries one call, not the stores and loads.
#[inline(never)]
pub fn call(n: Word, args: &[Word]) -> Word {
    // tp is six word-aligned words of this thread's own, set by its start
    // code; syscall touches only those and the registers a call changes,
    // and the kernel refuses a bad argument itself.
    // SAFETY: as above; and a word loaded with lw is in a word's range.
    unsafe {
        let p = rt_words();
        // Written out, not a loop: opt-level z keeps a loop's counting,
        // about half of each argument's instructions.
        let a = |k: usize| args.get(k).copied().unwrap_or(Word::ZERO);
        sw(p, n);
        sw(p.wrapping_add(3), a(0));
        sw(p.wrapping_add(6), a(1));
        sw(p.wrapping_add(9), a(2));
        sw(p.wrapping_add(12), a(3));
        sw(p.wrapping_add(15), a(4));
        syscall();
        lw(p)
    }
}

/// What the last call left in a1 (`k` = 0) to a5 (`k` = 4).
pub fn more(k: usize) -> Word {
    // SAFETY: as `call`'s; k past 4 reads a5.
    unsafe { lw(rt_words().wrapping_add(3 * (k.min(4) + 1))) }
}

// The calls whose arguments each fit 32 bits, in registers rather than
// the words at `tp` (lib/rust-sys.s): the pipes' reads and writes are
// the benchmark's hot path, and the heap's break is an address (#223,
// PR 8b). Each answers how many bytes, or the break, or a negative
// error, as an isize; a caller turns that into its own types.
unsafe extern "C" {
    /// SYS_READ from descriptor `fd` into the `n` bytes at `buf`, made
    /// again after a caught signal's E_INTR.
    pub fn read(fd: i32, buf: *mut u8, n: usize) -> isize;
    /// SYS_WRITE to descriptor `fd` from the `n` bytes at `buf`, as `read`.
    pub fn write(fd: i32, buf: *const u8, n: usize) -> isize;
    /// SYS_BRK: the break once it reaches `end` (BRK_QUERY asks).
    pub fn brk(end: usize) -> isize;
}

/// End with `code`.
pub fn exit(code: Word) -> ! {
    call(SYS_EXIT, &[code]);
    // SYS_EXIT does not come back.
    loop {}
}

/// End as a panic does, with RUST_PANIC.
pub fn abort() -> ! {
    // SAFETY: lib/rust-sys.s's abort takes nothing and does not come back.
    unsafe { raw_abort() }
}
