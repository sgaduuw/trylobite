// The Tryst part of the trylobite kernel (docs/kernel.md, "Tryst in the
// kernel"), built as a section of the kernel's code (tools/kernel.py), its
// names under `k$`: all of the kernel but its assembly, kernel/*.s, and the
// entropy pool, which is Rust (kernel/rust/trykern).
//
// The entries, what kernel/*.s calls, are here and nowhere else. A record
// crosses as its address, a yes or no as 1 or 0: `false` is -1 here.

mod boot;
mod console;
mod cred;
mod desc;
mod devices;
mod down;
mod globals;
mod harts;
mod info;
mod ipc;
mod jobs;
mod kdata;
mod lock;
mod mem;
mod names;
mod pages;
mod proc;
mod procinfo;
mod sched;
mod signal;
mod space;
mod spawn;
mod syscall;
mod thread;
mod wait;
mod word;

use proc::Proc;
use proc::lock_proc;
use proc::unlock_proc;

// With checks, whether this hart holds K, at the entries that run without it
// (pick, requeue, wake_one: design 7, C2; device_irqs: C3) and those still
// K's (the rest below), so a give or take missed on one of kernel/*.s's paths
// panics rather than racing.
fn no_k() {
    debug_assert(!lock::held(kdata::klock()));
}

fn has_k() {
    debug_assert(lock::held(kdata::klock()));
}

// The next process to run, made ST_RUNNING: its record, or 0 when none is
// ready (kernel/sched.s, pick; stuck says what then).
pub fn pick() -> Word {
    no_k();
    sched::pick()
}

// Process `p`, which ran until preempted or yielded, is ready again
// (kernel/sched.s, schedule).
pub fn requeue(p: Word) {
    no_k();
    sched::requeue(Proc::at(p))
}

// Nobody is ready: 0 to wait for work, 1 when every process has ended, 2
// when some wait and nothing can wake them, -1, SCHED given, when one was
// queued as it looked (kernel/sched.s, pick).
pub fn stuck() -> Word {
    sched::stuck()
}

// The free pages, and the kernel's tables after the program images
// (kernel/entry.s, at boot).
pub fn page_init() {
    pages::init()
}

// A free page, not cleared, for the log (kernel/console.s, at boot).
pub fn take_page() -> Word {
    let some = pages::reserve(1);
    debug_assert(some); // pages::init counted it in
    pages::take()
}

// Start init, with `how` in its a0: 1 if it started, else 0 (kernel/entry.s, at
// boot).
pub fn spawn_init(how: Word) -> Word {
    if spawn::init(how) { 1 } else { 0 }
}

// What the kernel found, on its log (kernel/entry.s, at boot).
pub fn boot_report() {
    boot::report()
}

// Start every other hart (kernel/entry.s, at boot).
pub fn start_harts() {
    harts::start_all()
}

// This hart serves the kernel from now (kernel/entry.s, ksecondary).
pub fn hart_joins() {
    harts::joins()
}

// This hart, of entry `k`, goes (kernel/harts.s, hart_leave).
pub fn hart_leaves(k: Word) {
    harts::leaves(k)
}

// Harts came or are to go (kernel/trap.s and sched.s, on hart 0).
pub fn hotplug_events() {
    harts::events()
}

// Ring a hart that waits for work if a process is still ready, as this
// hart returns to a process (kernel/trap.s, resume).
pub fn wake_one() {
    no_k();
    harts::wake_one()
}

// Devices want attention (kernel/trap.s and sched.s, on hart 0), without K
// (design 7, C3).
pub fn device_irqs() {
    no_k();
    devices::interrupts()
}

// Process or thread `p` has ended (kernel/syscall.s, release).
pub fn release(p: Word) {
    has_k();
    wait::release(Proc::at(p))
}

// Thread `p` faulted at `a`: 1 if it goes on, 0 if it is to end (kernel/trap.s,
// on_fault).
pub fn fault(p: Word, cause: Word, a: Word) -> Word {
    // A page fault comes without K (kernel/trap.s, ktrap: C4b), and every
    // other with it: on_fault takes it before a fault that ends.
    debug_assert(lock::held(kdata::klock()) != space::page_fault(cause));
    if space::fault(Proc::at(p), cause, a) { 1 } else { 0 }
}

// The process or thread `p` was found killed: it ends (kernel/trap.s, on_kill).
pub fn on_kill(p: Word) {
    has_k();
    thread::on_kill(Proc::at(p))
}

// Thread `p` may have a signal to take: act on one. 1 when it parks instead, its
// process stopped, and another is to run (kernel/trap.s, on_signal).
pub fn take_signal(p: Word) -> Word {
    has_k();
    // Under PROC: a signal taken may end or stop the process.
    lock_proc();
    let parks = signal::take(Proc::at(p));
    unlock_proc();
    if parks { 1 } else { 0 }
}

// Run the system call of thread `p`: 0 when it goes on, 1 when another is to run,
// 2 when it has ended (kernel/syscall.s).
pub fn on_syscall(p: Word) -> Word {
    syscall::run(Proc::at(p))
}
