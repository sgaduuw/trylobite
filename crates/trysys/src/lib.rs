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

use layout::word::{E_BADF, E_NOMEM, SYS_EXIT};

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

// In registers (lib/rust-sys.s), as each argument fits 32 bits; each
// leaves its answer whole in the first of the words at `tp`.
unsafe extern "C" {
    #[link_name = "read"]
    fn raw_read(fd: i32, buf: *mut u8, n: usize);
    #[link_name = "write"]
    fn raw_write(fd: i32, buf: *const u8, n: usize);
    #[link_name = "brk"]
    fn raw_brk(end: usize);
}

/// SYS_READ from descriptor `fd` into `buf`, made again after a caught
/// signal's E_INTR: how many bytes, or a negative error. A descriptor
/// past an i32 is E_BADF, as the kernel answers for one.
pub fn read(fd: Word, buf: &mut [u8]) -> Word {
    let Some(fd) = fd.to_i32() else { return E_BADF };
    // SAFETY: the kernel writes at most `buf.len()` bytes of `buf`, ours
    // to write; the entry touches only registers and the words at `tp`.
    unsafe {
        raw_read(fd, buf.as_mut_ptr(), buf.len());
        lw(rt_words())
    }
}

/// SYS_WRITE to descriptor `fd` from `buf`, as `read`.
pub fn write(fd: Word, buf: &[u8]) -> Word {
    let Some(fd) = fd.to_i32() else { return E_BADF };
    // SAFETY: as `read`'s; the kernel only reads `buf`.
    unsafe {
        raw_write(fd, buf.as_ptr(), buf.len());
        lw(rt_words())
    }
}

/// SYS_BRK: the break once it reaches `end` (BRK_QUERY asks), or a
/// negative error; an `end` no address holds is E_NOMEM.
pub fn brk(end: Word) -> Word {
    let Some(end) = end.to_usize() else { return E_NOMEM };
    // SAFETY: the kernel maps pages past the program's image, which no
    // Rust value holds; the entry touches only registers and `tp`'s words.
    unsafe {
        raw_brk(end);
        lw(rt_words())
    }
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
