//! The kernel's globals, defined in kernel/data.s and reached by name.
//! Each is a word (or, for `kversion`, a string of trytes); Rust sees
//! only its address.

use crate::word::{addr, load};

unsafe extern "C" {
    static ticks: u8;
    static ram_pages: u8;
    static free_count: u8;
    static log_base: u8;
    static log_pos: u8;
    pub static procs_at: u8;
    static kversion: u8;
    static names: u8;
    static clock_secs: u8;
    static clock_us: u8;
    static nidle: u8;
    static irq_armed: u8;
    static drivers: u8;
    static free_head: u8;
    static fresh_page: u8;
    static next_slot: u8;
    static nprog: u8;
    pub static epochs_at: u8;
    pub static seen_at: u8;
    pub static sleep_at: u8;
    pub static run_at: u8;
    static idle_harts: u8;
    static leaving: u8;
    static hart_started: u8;
    static hart_startedh: u8;
    static hart_user: u8;
    static hart_idle: u8;
    static hart_ran: u8;
    static hart_waits: u8;
    static booted: u8;
    static load_avg: u8;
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
        ticks, ram_pages, free_count, log_base, log_pos, irq_armed, free_head, fresh_page,
        next_slot, nprog, nidle, booted, clock_secs, clock_us, down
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
        ram_pages, free_count, free_head, fresh_page, next_slot, irq_armed, nidle, booted,
        clock_secs, clock_us, down
    );
}

/// The process table's first record. Inlined: Proc::of and Proc::pid
/// need it on every message.
#[inline(always)]
pub fn procs_base() -> *mut u8 {
    addr(load(unsafe { &raw const procs_at }))
}

/// The kernel's version, a 0-ended string of trytes.
pub fn version() -> *const u8 {
    &raw const kversion
}

/// The server names' first record (names.rs).
pub fn names_base() -> *mut u8 {
    (&raw const names).cast_mut()
}

/// Each interrupt source's driver's record, or 0: NSRC words (devices.rs).
pub fn drivers_base() -> *mut u8 {
    (&raw const drivers).cast_mut()
}

/// Each slot's tenants so far: NPROC words (see resume).
pub fn epochs_base() -> *mut u8 {
    addr(load(unsafe { &raw const epochs_at }))
}

/// 1 for each hart that waits for work, by hart + HART_MAX: NHART words.
pub fn idle_harts_base() -> *mut u8 {
    (&raw const idle_harts).cast_mut()
}

/// The time CSR when the kernel started each hart, by hart + HART_MAX.
pub fn hart_started_base() -> *mut u8 {
    (&raw const hart_started).cast_mut()
}

/// ... and its high word, by index: NHART words.
pub fn hart_startedh_base() -> *mut u8 {
    (&raw const hart_startedh).cast_mut()
}

/// Ticks each hart ran processes in user mode (ktrap adds them).
pub fn hart_user_base() -> *mut u8 {
    (&raw const hart_user).cast_mut()
}

/// Ticks each hart waited for work (idle, kernel/sched.s).
pub fn hart_idle_base() -> *mut u8 {
    (&raw const hart_idle).cast_mut()
}

/// The time each hart last resumed a process, 0 while in the kernel.
pub fn hart_ran_base() -> *mut u8 {
    (&raw const hart_ran).cast_mut()
}

/// The time each hart began to wait for work, 0 while not idle.
pub fn hart_waits_base() -> *mut u8 {
    (&raw const hart_waits).cast_mut()
}

/// The load averages over 1, 5 and 15 minutes: 3 words (sched.tst).
pub fn load_avg_base() -> *mut u8 {
    (&raw const load_avg).cast_mut()
}

/// 1 for each hart the platform asked to go, by hart + HART_MAX.
pub fn leaving_base() -> *mut u8 {
    (&raw const leaving).cast_mut()
}
