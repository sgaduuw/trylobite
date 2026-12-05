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
    static sleepers: u8;
    static next_wake: u8;
    static next_wakeh: u8;
    static clock_secs: u8;
    static clock_us: u8;
    static nready: u8;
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
    static nsleep: u8;
    pub static run_at: u8;
    static run_head: u8;
    static nrun: u8;
    static fpu_owner: u8;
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
    static next_load: u8;
    static next_loadh: u8;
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
        ticks, ram_pages, free_count, log_base, log_pos, sleepers, next_wake, next_wakeh,
        irq_armed, free_head, fresh_page, next_slot, nprog, nready, nidle, booted, next_load,
        next_loadh, clock_secs, clock_us, nsleep, run_head, nrun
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
        sleepers, next_wake, next_wakeh, ram_pages, free_count, free_head, fresh_page, next_slot,
        irq_armed, nready, nidle, booted, next_load, next_loadh, clock_secs, clock_us, nsleep,
        run_head, nrun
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

/// The sleepers' list: NPROC words, nsleep of them process numbers
/// (sched.rs).
pub fn sleep_base() -> *mut u8 {
    addr(load(unsafe { &raw const sleep_at }))
}

/// The run queue: a ring of NPROC words, nrun of them process numbers
/// from run_head on (sched.rs).
pub fn run_base() -> *mut u8 {
    addr(load(unsafe { &raw const run_at }))
}

/// Whose bank each hart's coprocessor holds, a record or 0: NHART words.
pub fn fpu_owner_base() -> *mut u8 {
    (&raw const fpu_owner).cast_mut()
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

/// The load averages over 1, 5 and 15 minutes: 3 words (sched.rs).
pub fn load_avg_base() -> *mut u8 {
    (&raw const load_avg).cast_mut()
}

/// 1 for each hart the platform asked to go, by hart + HART_MAX.
pub fn leaving_base() -> *mut u8 {
    (&raw const leaving).cast_mut()
}
