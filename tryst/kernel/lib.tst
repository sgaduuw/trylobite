// The Tryst part of the trylobite kernel (docs/kernel.md, "Tryst in the
// kernel"), built as a section of the kernel's code (tools/kernel.py), its
// names under `k$`. It takes the place of the Rust part, kernel/rust/trykern,
// a module at a time; until that is gone, each calls the other.
//
// The entries are here and nowhere else: what kernel/*.s calls, and what
// the Rust still does (kernel/rust/trykern/src/tryst.rs declares those).
// Only two things may cross between the two languages: a record's
// address, and a number from 0 to 2^31 - 1. The Rust holds an i32 as its
// unsigned value, so a negative number would arrive as another, and it
// takes `false`, which is -1 here, for true.

mod boot;
mod console;
mod devices;
mod globals;
mod harts;
mod info;
mod kdata;
mod mem;
mod proc;
mod sched;
mod word;

use layout::PCB_A0;
use proc::Proc;

// The next process to run, made ST_RUNNING: its record, or 0 when none is
// ready (kernel/sched.s, pick; stuck says what then).
pub fn pick() -> Word {
    sched::pick()
}

// Process `p`, which ran until preempted or yielded, is ready again
// (kernel/sched.s, schedule).
pub fn requeue(p: Word) {
    sched::requeue(Proc::at(p))
}

// Nobody is ready: 0 to wait for work, 1 when every process has ended, 2
// when some wait and nothing can wake them (kernel/sched.s, pick).
pub fn stuck() -> Word {
    sched::stuck()
}

// Process `p` is ready: it joins the run queue (the Rust's Proc::ready).
pub fn enqueue(p: Word) {
    sched::enqueue(Proc::at(p))
}

// Record `p` is about to have a new tenant: it leaves the run queue and
// the sleepers' list (the Rust's mm::claim).
pub fn unlist(p: Word) {
    sched::unlist(Proc::at(p))
}

// Process `p` sleeps until the time in its saved a1 and a2 (the Rust's
// sleep). The time stays in the record: a word of it can be any number,
// which may not cross.
pub fn sleeps(p: Word) {
    let p = Proc::at(p);
    sched::sleeps_until(p, p.until())
}

// Process `p` has an alarm set, for the time in PCB_ALARM and PCB_ALARMH
// (the Rust's alarm).
pub fn alarmed(p: Word) {
    let p = Proc::at(p);
    sched::sleeps_until(p, p.alarm())
}

// A stage of the shutdown begins, which has DOWN_WAIT ticks (the Rust's
// down.rs).
pub fn down_waits() {
    sched::down_waits()
}

// What the kernel found, on its log (kernel/entry.s, at boot).
pub fn boot_report() {
    boot::report()
}

// Start every other hart (kernel/entry.s, at boot).
pub fn start_harts() {
    harts::start_all()
}

// Harts came or are to go (kernel/trap.s and sched.s, on hart 0).
pub fn hotplug_events() {
    harts::events()
}

// Something is ready to run: ring a hart that waits for work (the Rust's
// Proc::ready, and kernel/harts.s as a hart leaves).
pub fn wake_one() {
    harts::wake_one()
}

// Devices want attention (kernel/trap.s and sched.s, on hart 0).
pub fn device_irqs() {
    devices::interrupts()
}

// Process `p` has ended, and drives nothing now (the Rust's rk_release).
pub fn drv_ended(p: Word) {
    devices::ended(Proc::at(p))
}

// The system calls. Each leaves its result, which may be below 0, in the
// caller's saved a0 (the Rust's syscall.rs calls these).

pub fn sys_drive(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, devices::drive(p))
}

pub fn sys_arm(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, devices::arm(p))
}

pub fn sys_log(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, info::log(p))
}

pub fn sys_info(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, info::info(p))
}

pub fn sys_hartinfo(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, info::hartinfo(p))
}
