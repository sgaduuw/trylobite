// The kernel's globals, defined in kernel/data.s. Each function here reads
// or writes one under the lock kernel/data.s names for it (the accessors'
// SAFETY notes predate the split and say the kernel lock: #234's phase B
// put every word under its own; the words a call without K touches, phase
// C1, are SCHED's, taken for them, by an audit of the call paths). info
// reads load_avg, ticks, ram_pages and free_count with no lock at all
// since C4a (booted under CLOCK): a word each, racy by design (the lock
// split, section 3.1).

use globals;
use lock;
use word::Time;
use word::load_tryte;

// The locks' addresses (kernel/lock.s): SCHED, PAGES, CLOCK, C, and hart
// k's H.
pub fn sched_lk() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::sched_lk) as Word }
}

pub fn pages_lk() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::pages_lk) as Word }
}

pub fn clock_lk() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::clock_lk) as Word }
}

pub fn con_lk() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::con_lk) as Word }
}

pub fn proc_lk() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::proc_lk) as Word }
}

// K's address, for a check that a call holds it or not (syscall::run).
pub fn klock() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::klock) as Word }
}

// The hold words' addresses, for lock::hold (ipc.tst).
pub fn copy_hold() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::copy_hold) as Word }
}

pub fn call_hold() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::call_hold) as Word }
}

pub fn take_hold() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::take_hold) as Word }
}

pub fn intr_hold() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::intr_hold) as Word }
}

pub fn clear_hold() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::clear_hold) as Word }
}

pub fn info_hold() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::info_hold) as Word }
}

pub fn gap_seen() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::gap_seen) as Word }
}

pub fn alarm_hold() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::alarm_hold) as Word }
}

pub fn down_hold() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::down_hold) as Word }
}

pub fn futex_hold() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::futex_hold) as Word }
}

pub fn recv_hold() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::recv_hold) as Word }
}

pub fn killed_sleeps() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::killed_sleeps) as Word }
}

pub fn proc_hold() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::proc_hold) as Word }
}

pub fn sleep_hold() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::sleep_hold) as Word }
}

pub fn proc_gone() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::proc_gone) as Word }
}

pub fn grow_hold() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::grow_hold) as Word }
}

pub fn start_hold() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::start_hold) as Word }
}

pub fn give_hold() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::give_hold) as Word }
}

pub fn env_hold() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::env_hold) as Word }
}

pub fn exit_hold() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::exit_hold) as Word }
}

pub fn exit_kills() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::exit_kills) as Word }
}

pub fn pass_hold() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::pass_hold) as Word }
}

pub fn pages_back() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::pages_back) as Word }
}

pub fn start_refused() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::start_refused) as Word }
}

pub fn stale_alarms() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::stale_alarms) as Word }
}

pub fn down_early() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::down_early) as Word }
}

pub fn names_lk() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::names_lk) as Word }
}

pub fn dev_lk() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::dev_lk) as Word }
}

// Whether hart k's window is open (kernel/lock.s): its sequence count is
// a multiple of 3 while it is closed.
pub fn in_window(k: Word) -> bool {
    // SAFETY: a word of the NHART in kernel/data.s.
    unsafe { globals::hart_seq[k] % 3 != 0 }
}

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
    debug_assert(lock::held(sched_lk()));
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
    debug_assert(lock::held(sched_lk()));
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
    debug_assert(lock::held(sched_lk()));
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
    debug_assert(lock::held(sched_lk()));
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
    debug_assert(lock::held(sched_lk()));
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
    debug_assert(lock::held(sched_lk()));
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
    debug_assert(lock::held(sched_lk()));
    // SAFETY: as load_avg's.
    unsafe {
        globals::load_avg[k] = w;
    }
}

// How many sources are armed: not 0 while a driver waits for its device's
// interrupt. DEV's; stuck reads it without (design 5.4).
pub fn irq_armed() -> Word {
    // SAFETY: a word of kernel/data.s.
    unsafe { globals::irq_armed }
}

pub fn set_irq_armed(w: Word) {
    debug_assert(lock::held(dev_lk()));
    // SAFETY: as irq_armed's.
    unsafe {
        globals::irq_armed = w;
    }
}

// How far shutting down has come once init has died (down.tst), else 0.
pub fn down() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::down }
}

pub fn set_down(w: Word) {
    // SAFETY: as down's.
    unsafe {
        globals::down = w;
    }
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

// The record of source `src`'s driver, for `src` from 1 to NSRC, or 0 when
// nobody drives it. DEV's; a process's own entry changes only by its own
// drive or end, so it may read that one without (devices::drives).
pub fn driver(src: Word) -> Word {
    // SAFETY: a word of the NSRC in kernel/data.s.
    unsafe { globals::drivers[src - 1] }
}

pub fn set_driver(src: Word, w: Word) {
    debug_assert(lock::held(dev_lk()));
    // SAFETY: as driver's.
    unsafe {
        globals::drivers[src - 1] = w;
    }
}

// The server names' first record's address (names.tst).
pub fn names_at() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::names) as Word }
}

// The process table's address: NPROC records.
pub fn procs_at() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::procs_at }
}

// Each slot's tenants so far: the address of NPROC words (see resume).
pub fn epochs_at() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::epochs_at }
}

// The record, or the table's end, where the search for a free slot starts.
pub fn next_slot() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::next_slot }
}

pub fn set_next_slot(w: Word) {
    // SAFETY: as next_slot's.
    unsafe {
        globals::next_slot = w;
    }
}

// Where the tables are, at boot: the process table, the slots' epochs, those each
// hart has seen, the sleepers' list and the run queue.
pub fn set_tables(procs: Word, epochs: Word, seen: Word, sleep: Word, run: Word) {
    // SAFETY: words of kernel/data.s, before anything uses the tables.
    unsafe {
        globals::procs_at = procs;
        globals::epochs_at = epochs;
        globals::seen_at = seen;
        globals::sleep_at = sleep;
        globals::run_at = run;
    }
}

// Timer interrupts taken since boot.
pub fn ticks() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::ticks }
}

// Pages of RAM the kernel uses.
pub fn ram_pages() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::ram_pages }
}

pub fn set_ram_pages(w: Word) {
    // SAFETY: as ram_pages's.
    unsafe {
        globals::ram_pages = w;
    }
}

// ... of them free.
pub fn free_count() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::free_count }
}

pub fn set_free_count(w: Word) {
    debug_assert(lock::held(pages_lk()));
    // SAFETY: as free_count's.
    unsafe {
        globals::free_count = w;
    }
}

// The first page of the list of those given back, or 0 (pages.tst).
pub fn free_head() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::free_head }
}

pub fn set_free_head(w: Word) {
    debug_assert(lock::held(pages_lk()));
    // SAFETY: as free_head's.
    unsafe {
        globals::free_head = w;
    }
}

// The first page never handed out.
pub fn fresh_page() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::fresh_page }
}

pub fn set_fresh_page(w: Word) {
    debug_assert(lock::held(pages_lk()));
    // SAFETY: as fresh_page's.
    unsafe {
        globals::fresh_page = w;
    }
}

// How many programs the image brings.
pub fn nprog() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::nprog }
}

// The address of the log's first tryte: a ring of LOG_SIZE.
pub fn log_base() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::log_base }
}

// How many code points the kernel ever printed.
pub fn log_pos() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::log_pos }
}

// The time of day's offset from the real-time clock: seconds, then
// microseconds from 0 to 999,999.
pub fn clock_secs() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::clock_secs }
}

pub fn clock_us() -> Word {
    // SAFETY: as clock_secs's.
    unsafe { globals::clock_us }
}

pub fn set_clock(secs: Word, us: Word) {
    debug_assert(us >= 0 && us < 1000000);
    debug_assert(lock::held(clock_lk()));
    // SAFETY: as clock_secs's.
    unsafe {
        globals::clock_secs = secs;
        globals::clock_us = us;
    }
}

// The real-time clock at boot, in Unix seconds.
pub fn booted() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::booted }
}

pub fn set_booted(w: Word) {
    debug_assert(lock::held(clock_lk()));
    // SAFETY: as booted's.
    unsafe {
        globals::booted = w;
    }
}

// How many harts wait for work.
pub fn nidle() -> Word {
    // SAFETY: a word of kernel/data.s, under the kernel lock.
    unsafe { globals::nidle }
}

pub fn set_nidle(w: Word) {
    debug_assert(lock::held(sched_lk()));
    // SAFETY: as nidle's.
    unsafe {
        globals::nidle = w;
    }
}

pub fn nup() -> Word {
    // SAFETY: a word of kernel/data.s, under SCHED.
    unsafe { globals::nup }
}

pub fn set_nup(w: Word) {
    debug_assert(lock::held(sched_lk()));
    // SAFETY: as nup's.
    unsafe {
        globals::nup = w;
    }
}

// What follows is a word a hart, hart h's at h + HART_MAX.

// 1 while the hart waits for work.
pub fn idle_harts(k: Word) -> Word {
    // SAFETY: a word of the NHART in kernel/data.s, under the kernel lock.
    unsafe { globals::idle_harts[k] }
}

pub fn set_idle_harts(k: Word, w: Word) {
    debug_assert(lock::held(sched_lk()));
    // SAFETY: as idle_harts's.
    unsafe {
        globals::idle_harts[k] = w;
    }
}

// Whether the platform asked the hart to go, 1 or 0.
pub fn set_leaving(k: Word, w: Word) {
    debug_assert(lock::held(sched_lk()));
    // SAFETY: a word of the NHART in kernel/data.s, under the kernel lock.
    unsafe {
        globals::leaving[k] = w;
    }
}

// When the kernel started the hart.
pub fn hart_started(k: Word) -> Time {
    // SAFETY: two words of the NHART in kernel/data.s, under the kernel lock.
    unsafe { Time { high: globals::hart_startedh[k], low: globals::hart_started[k] } }
}

// The hart starts at `now`: what it did with its time counts from there.
pub fn start_times(k: Word, now: Time) {
    debug_assert(in_window(k));
    // SAFETY: the hart is stopped, so nothing else writes these.
    unsafe {
        globals::hart_started[k] = now.low;
        globals::hart_startedh[k] = now.high;
        globals::hart_user[k] = 0;
        globals::hart_idle[k] = 0;
        globals::hart_lock[k] = 0;
        globals::hart_ran[k] = 0;
        globals::hart_waits[k] = 0;
        globals::hart_woke[k] = 0;
        globals::hart_left[k] = 0;
    }
}

// Ticks the hart ran processes in user mode (ktrap adds them).
pub fn hart_user(k: Word) -> Word {
    // SAFETY: a word of the NHART in kernel/data.s, under the kernel lock.
    unsafe { globals::hart_user[k] }
}

// Ticks the hart waited for work (idle, kernel/sched.s).
pub fn hart_idle(k: Word) -> Word {
    // SAFETY: a word of the NHART in kernel/data.s, under the kernel lock.
    unsafe { globals::hart_idle[k] }
}

// Ticks the hart waited for the kernel's locks (lfold adds them).
pub fn hart_lock(k: Word) -> Word {
    // SAFETY: a word of the NHART in kernel/data.s, under the kernel lock.
    unsafe { globals::hart_lock[k] }
}

// The clock's low word as the hart last resumed a process, 0 while it is in
// the kernel.
pub fn hart_ran(k: Word) -> Word {
    // SAFETY: a word of the NHART in kernel/data.s, under the kernel lock.
    unsafe { globals::hart_ran[k] }
}

// The clock's low word as the hart began to wait for work, 0 while it does not.
pub fn hart_waits(k: Word) -> Word {
    // SAFETY: a word of the NHART in kernel/data.s, under the kernel lock.
    unsafe { globals::hart_waits[k] }
}

// The time the hart's wfi ended, 0 while it still waits: sched.s's idle
// writes it without the lock, a word at once, before it takes the lock.
pub fn hart_woke(k: Word) -> Word {
    // SAFETY: a word of the NHART in kernel/data.s.
    unsafe { globals::hart_woke[k] }
}

// When the hart last trapped from user mode: ktrap writes it before it takes
// the lock, a word at once; resume sets it to hart_ran, so a later time means
// the stretch has ended there (kernel/trap.s).
pub fn hart_left(k: Word) -> Word {
    // SAFETY: a word of the NHART in kernel/data.s.
    unsafe { globals::hart_left[k] }
}

// The floors: how far a look counted the hart's stretch of user mode, and
// of idle (info.tst, user_end and idle_end); ktrap and idle count each at
// least so far. The hart resets them as a stretch begins, in its window;
// looks only raise them (lock::raise, design section 5.5).
pub fn hart_seen(k: Word) -> Word {
    // SAFETY: a word of the NHART in kernel/data.s.
    unsafe { globals::hart_seen[k] }
}

pub fn hart_seen_at(k: Word) -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::hart_seen[k]) as Word }
}

pub fn hart_dozed(k: Word) -> Word {
    // SAFETY: a word of the NHART in kernel/data.s.
    unsafe { globals::hart_dozed[k] }
}

pub fn hart_dozed_at(k: Word) -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::hart_dozed[k]) as Word }
}

// The address of the kernel's version, a 0-ended string.
pub fn version_at() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::kversion) as Word }
}

// The version's code point `i`, none past its 0.
pub fn version(i: Word) -> Word {
    load_tryte(version_at() + i)
}

// firmware/boot.s: where every hart starts, untranslated.
pub fn boot() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::boot) as Word }
}

// kernel/entry.s: where a hart the kernel starts enters it.
pub fn ksecondary() -> Word {
    // SAFETY: only its address.
    unsafe { builtin::addr(globals::ksecondary) as Word }
}
