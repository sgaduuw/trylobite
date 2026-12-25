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
mod cred;
mod desc;
mod devices;
mod globals;
mod harts;
mod info;
mod ipc;
mod jobs;
mod kdata;
mod mem;
mod names;
mod pages;
mod proc;
mod procinfo;
mod sched;
mod signal;
mod space;
mod spawn;
mod thread;
mod wait;
mod word;

use layout::E_PERM;
use layout::IO_READ;
use layout::IO_WRITE;
use layout::PCB_A0;
use layout::PCB_A1;
use layout::PCB_A2;
use layout::PCB_A3;
use layout::PCB_RGID;
use layout::PCB_RUID;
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

// A stage of the shutdown begins, which has DOWN_WAIT ticks (the Rust's
// down.rs).
pub fn down_waits() {
    sched::down_waits()
}

// The free pages, and the kernel's tables after the program images
// (kernel/entry.s, at boot).
pub fn page_init() {
    pages::init()
}

// A free page, not cleared, for the log (kernel/console.s, at boot).
pub fn take_page() -> Word {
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

// Harts came or are to go (kernel/trap.s and sched.s, on hart 0).
pub fn hotplug_events() {
    harts::events()
}

// Something is ready to run: ring a hart that waits for work
// (kernel/harts.s, as a hart leaves).
pub fn wake_one() {
    harts::wake_one()
}

// Devices want attention (kernel/trap.s and sched.s, on hart 0).
pub fn device_irqs() {
    devices::interrupts()
}

// Process or thread `p` has ended (kernel/syscall.s, release).
pub fn release(p: Word) {
    wait::release(Proc::at(p))
}

// Thread `p` faulted at `a`: 1 if it goes on, 0 if it is to end (kernel/trap.s,
// on_fault).
pub fn fault(p: Word, cause: Word, a: Word) -> Word {
    if space::fault(Proc::at(p), cause, a) { 1 } else { 0 }
}

// Process `p`'s stack is to reach `pages` pages below its own page: 1, or 0 if it
// cannot (the Rust's mem.rs).
pub fn grow_stack(p: Word, pages: Word) -> Word {
    if space::grow_stack(Proc::at(p), pages) { 1 } else { 0 }
}

// The process or thread `p` was found killed: it ends (kernel/trap.s, on_kill).
pub fn on_kill(p: Word) {
    thread::on_kill(Proc::at(p))
}

// Send signal `sig` to process `q` (the Rust's down.rs).
pub fn post(q: Word, sig: Word) {
    signal::post(Proc::at(q), sig);
}

// Thread `p` may have a signal to take: act on one. 1 when it parks instead, its
// process stopped, and another is to run (kernel/trap.s, on_signal).
pub fn take_signal(p: Word) -> Word {
    if signal::take(Proc::at(p)) { 1 } else { 0 }
}

// Thread `p` has gone to sleep in a system call with PCB_SIGNOTE set (the Rust's
// rk_syscall).
pub fn interrupt_sleeper(p: Word) {
    signal::interrupt_sleeper(Proc::at(p))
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

pub fn sys_register(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, names::register(p))
}

pub fn sys_proc(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, procinfo::info(p))
}

pub fn sys_name(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, procinfo::name(p))
}

pub fn sys_alarm(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, procinfo::alarm(p))
}

pub fn sys_kill(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, wait::kill(p))
}

pub fn sys_setpgrp(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, jobs::setpgrp(p))
}

pub fn sys_getpgrp(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, jobs::getpgrp(p))
}

pub fn sys_killpg(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, jobs::killpg(p))
}

pub fn sys_orphaned(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, jobs::group_orphaned(p))
}

pub fn sys_send(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, ipc::send(p))
}

pub fn sys_reply(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, ipc::reply(p))
}

pub fn sys_conout(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, console::conout(p))
}

pub fn sys_pass(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, ipc::pass(p))
}

pub fn sys_copyin(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, ipc::copyin(p))
}

pub fn sys_copyout(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, ipc::copyout(p))
}

pub fn sys_notify(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, ipc::notify(p))
}

pub fn sys_close(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, desc::close(p))
}

pub fn sys_dup2(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, desc::dup2(p))
}

pub fn sys_give(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, desc::give(p))
}

pub fn sys_reserve(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, desc::reserve(p))
}

pub fn sys_fill(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, desc::fill(p))
}

pub fn sys_fdflags(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, desc::fdflags(p))
}

pub fn sys_thread(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, thread::start(p))
}

// A process's first thread has the process number getpid gives.
pub fn sys_gettid(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, p.pid())
}

pub fn sys_sigaction(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, signal::sigaction(p))
}

pub fn sys_sigmask(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, signal::sigmask(p))
}

pub fn sys_spawn(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, spawn::program(p))
}

pub fn sys_loadw(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, spawn::loadw(p))
}

pub fn sys_environ(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, spawn::environ(p))
}

pub fn sys_window(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, space::window(p))
}

pub fn sys_brk(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, space::brk(p))
}

pub fn sys_phys(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, space::phys(p))
}

pub fn sys_getcred(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, cred::getcred(p))
}

pub fn sys_setuid(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, cred::set_ids(p, PCB_RUID))
}

pub fn sys_setgid(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, cred::set_ids(p, PCB_RGID))
}

pub fn sys_setgroups(p: Word) {
    let p = Proc::at(p);
    p.set(PCB_A0, cred::setgroups(p))
}

// These two leave a1 as well.

pub fn sys_spawnw(p: Word) {
    spawn::file(Proc::at(p))
}

pub fn sys_spawnas(p: Word) {
    spawn::file_as(Proc::at(p))
}

// Its registers are the frame's, a0 with them.
pub fn sys_sigreturn(p: Word) {
    signal::sigreturn(Proc::at(p))
}

// 2 if the caller, a thread, ends, else 0 with its result.
pub fn sys_texit(p: Word) -> Word {
    let p = Proc::at(p);
    if thread::exit(p) {
        return 2;
    }
    p.set(PCB_A0, E_PERM);
    0
}

// These may block instead: 1 if the caller does, and another process is to
// run, else 0. They leave their results, a1 among them, in its record.

pub fn sys_lookup(p: Word) -> Word {
    if names::lookup(Proc::at(p)) { 1 } else { 0 }
}

pub fn sys_sleep(p: Word) -> Word {
    if procinfo::sleep(Proc::at(p)) { 1 } else { 0 }
}

pub fn sys_wait(p: Word) -> Word {
    if wait::wait(Proc::at(p)) { 1 } else { 0 }
}

pub fn sys_waitpid(p: Word) -> Word {
    if wait::waitpid(Proc::at(p)) { 1 } else { 0 }
}

pub fn sys_recv(p: Word) -> Word {
    if ipc::recv(Proc::at(p)) { 1 } else { 0 }
}

pub fn sys_call(p: Word) -> Word {
    if ipc::user_call(Proc::at(p)) { 1 } else { 0 }
}

pub fn sys_receive(p: Word) -> Word {
    if ipc::receive(Proc::at(p)) { 1 } else { 0 }
}

pub fn sys_iocall(p: Word) -> Word {
    if desc::iocall(Proc::at(p)) { 1 } else { 0 }
}

pub fn sys_join(p: Word) -> Word {
    if thread::join(Proc::at(p)) { 1 } else { 0 }
}

pub fn sys_futex(p: Word) -> Word {
    if thread::futex(Proc::at(p)) { 1 } else { 0 }
}

pub fn sys_read(p: Word) -> Word {
    let p = Proc::at(p);
    if desc::io(p, IO_READ, p.get(PCB_A2), p.get(PCB_A3)) { 1 } else { 0 }
}

pub fn sys_write(p: Word) -> Word {
    let p = Proc::at(p);
    if desc::io(p, IO_WRITE, p.get(PCB_A2), p.get(PCB_A3)) { 1 } else { 0 }
}
