//! The kernel's globals, defined in kernel/data.s and reached by name.
//! Each is a word or a table; Rust sees only its address.

use crate::word::{addr, load};

unsafe extern "C" {
    static ram_pages: u8;
    static free_count: u8;
    pub static procs_at: u8;
    static names: u8;
    static clock_secs: u8;
    static clock_us: u8;
    static drivers: u8;
    static free_head: u8;
    static fresh_page: u8;
    static next_slot: u8;
    static nprog: u8;
    pub static epochs_at: u8;
    pub static seen_at: u8;
    pub static sleep_at: u8;
    pub static run_at: u8;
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
    word_of!(
        free_count, free_head, fresh_page, next_slot, nprog, booted, clock_secs, clock_us,
        down
    );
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
    set_word_of!(
        ram_pages, free_count, free_head, fresh_page, next_slot, booted, clock_secs,
        clock_us, down
    );
}

/// The process table's first record. Inlined: Proc::of and Proc::pid
/// need it on every message.
#[inline(always)]
pub fn procs_base() -> *mut u8 {
    addr(load(unsafe { &raw const procs_at }))
}

/// The server names' first record (names.rs).
pub fn names_base() -> *mut u8 {
    (&raw const names).cast_mut()
}

/// Each interrupt source's driver's record, or 0: NSRC words (devices.tst).
pub fn drivers_base() -> *mut u8 {
    (&raw const drivers).cast_mut()
}

/// Each slot's tenants so far: NPROC words (see resume).
pub fn epochs_base() -> *mut u8 {
    addr(load(unsafe { &raw const epochs_at }))
}
