//! The kernel's globals, defined in kernel/data.s and reached by name.
//! Each is a word or a table; Rust sees only its address.

use crate::word::{addr, load};

unsafe extern "C" {
    static procs_at: u8;
    static clock_secs: u8;
    static clock_us: u8;
    static booted: u8;
    static down: u8;
}

macro_rules! word_of {
    ($($name:ident),*) => {$(
        #[inline(always)]
        pub fn $name() -> Word {
            load(unsafe { &raw const super::$name })
        }
    )*};
}

// Each is read under the kernel lock, which every system call holds.
pub mod read {
    use crate::word::{Word, load};
    word_of!(booted, clock_secs, clock_us, down);
}

macro_rules! set_word_of {
    ($($name:ident),*) => {$(
        #[inline(always)]
        pub fn $name(w: Word) {
            store(unsafe { &raw const super::$name }.cast_mut(), w)
        }
    )*};
}

// ... and written under it.
pub mod write {
    use crate::word::{Word, store};
    set_word_of!(booted, clock_secs, clock_us, down);
}

/// The process table's first record. Inlined: Proc::of and Proc::pid
/// need it on every message.
#[inline(always)]
pub fn procs_base() -> *mut u8 {
    addr(load(unsafe { &raw const procs_at }))
}
