// The kernel's globals, defined in kernel/data.s. Each function here reads
// or writes one under the kernel lock, which every entry of the section is
// called with.

use globals;
use word::Time;

// The run queue's address: a ring of NPROC words, nrun of them process
// numbers from run_head on.
pub fn run_at() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::run_at }
}

// The run queue's first entry, by index.
pub fn run_head() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::run_head }
}

pub fn set_run_head(w: Word) {
    // SAFETY: as run_head's.
    unsafe {
        globals::run_head = w;
    }
}

// How many entries the run queue has.
pub fn nrun() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::nrun }
}

pub fn set_nrun(w: Word) {
    // SAFETY: as nrun's.
    unsafe {
        globals::nrun = w;
    }
}

// The sleepers' list's address: NPROC words, nsleep of them process numbers.
pub fn sleep_at() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::sleep_at }
}

// How many are on the sleepers' list.
pub fn nsleep() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::nsleep }
}

pub fn set_nsleep(w: Word) {
    // SAFETY: as nsleep's.
    unsafe {
        globals::nsleep = w;
    }
}

// Not 0 while one on the list may sleep or have an alarm set.
pub fn sleepers() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::sleepers }
}

pub fn set_sleepers(w: Word) {
    // SAFETY: as sleepers's.
    unsafe {
        globals::sleepers = w;
    }
}

// The earliest time one of them waits for, while sleepers says one may.
pub fn next_wake() -> Time {
    // SAFETY: two words of kernel/data.s, under the kernel lock.
    unsafe { Time { high: globals::next_wakeh, low: globals::next_wake } }
}

pub fn set_next_wake(at: Time) {
    // SAFETY: as next_wake's.
    unsafe {
        globals::next_wakeh = at.high;
        globals::next_wake = at.low;
    }
}

// When the next sample of the load is due.
pub fn next_load() -> Time {
    // SAFETY: two words of kernel/data.s, under the kernel lock.
    unsafe { Time { high: globals::next_loadh, low: globals::next_load } }
}

pub fn set_next_load(at: Time) {
    // SAFETY: as next_load's.
    unsafe {
        globals::next_loadh = at.high;
        globals::next_load = at.low;
    }
}

// The load average over 1, 5 or 15 minutes, `k` 0 to 2, LOAD_ONE a process.
pub fn load_avg(k: Word) -> Word {
    // SAFETY: a word of the three in kernel/data.s, under the kernel lock.
    unsafe { globals::load_avg[k] }
}

pub fn set_load_avg(k: Word, w: Word) {
    // SAFETY: as load_avg's.
    unsafe {
        globals::load_avg[k] = w;
    }
}

// Not 0 while a driver waits for its device's interrupt.
pub fn irq_armed() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::irq_armed }
}

// Not 0 once init has died and the kernel shuts down (the Rust's down.rs).
pub fn down() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::down }
}

// When the stage that is at goes on at the latest, while down is not 0.
pub fn down_end() -> Time {
    // SAFETY: two words of kernel/data.s, under the kernel lock.
    unsafe { Time { high: globals::down_ath, low: globals::down_at } }
}

pub fn set_down_end(at: Time) {
    // SAFETY: as down_end's.
    unsafe {
        globals::down_ath = at.high;
        globals::down_at = at.low;
    }
}

// The process table's address: NPROC records.
pub fn procs_at() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::procs_at }
}
