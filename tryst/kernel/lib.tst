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
mod proc;
mod procinfo;
mod sched;
mod signal;
mod thread;
mod wait;
mod word;

use layout::E_PERM;
use layout::IO_READ;
use layout::IO_WRITE;
use layout::PATH_MAX;
use layout::PCB_A0;
use layout::PCB_A1;
use layout::PCB_A2;
use layout::PCB_A3;
use layout::SIGKILL;
use layout::WAIT_KILLED;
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

// Process `p` is ready: it joins the run queue (the Rust's Proc::ready, of a new one).
pub fn enqueue(p: Word) {
    sched::enqueue(Proc::at(p))
}

// Record `p` is about to have a new tenant: it leaves the run queue and
// the sleepers' list (the Rust's mm::claim).
pub fn unlist(p: Word) {
    sched::unlist(Proc::at(p))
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

// Process `p` has ended and its pages are free (the Rust's rk_release).
pub fn bury(p: Word) {
    wait::bury(Proc::at(p))
}

// Thread `t` has ended (the Rust's rk_release).
pub fn bury_thread(t: Word) {
    thread::bury(Proc::at(t))
}

// The process of `p`, itself or a thread of it, ends as p's saved a0 and a1 say,
// unless it is ending already (the Rust's rk_release).
pub fn ends(p: Word) {
    let p = Proc::at(p);
    thread::end(p.space(), p.get(PCB_A0), p.get(PCB_A1))
}

// Process `q` ends, as killed (the Rust's mm.rs, of one whose image will never
// be whole).
pub fn kill(q: Word) {
    thread::end(Proc::at(q), WAIT_KILLED, SIGKILL)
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

// Thread `p` divided by zero: 1 if its SIGFPE handler runs, 0 if it is a fault
// (the Rust's rk_fault).
pub fn sigfpe(p: Word) -> Word {
    if signal::fault(Proc::at(p)) { 1 } else { 0 }
}

// Thread `p` has gone to sleep in a system call with PCB_SIGNOTE set (the Rust's
// rk_syscall).
pub fn interrupt_sleeper(p: Word) {
    signal::interrupt_sleeper(Proc::at(p))
}

// Whether process `p` drives a device (the Rust's mm.rs, phys).
pub fn drives_any(p: Word) -> Word {
    if wait::drives_any(Proc::at(p)) { 1 } else { 0 }
}

// Process `c`, new, joins the group its parent, process `par`, chose for it, and
// ignores and blocks the signals par does (the Rust's mm.rs, at spawn).
pub fn inherit(c: Word, par: Word) {
    let c = Proc::at(c);
    let par = Proc::at(par);
    jobs::join(c, par);
    signal::inherit(c, par)
}

// Name process `p` after the string at `at`, a buffer of PATH_MAX + 1 trytes
// in the kernel's memory (the Rust's mm.rs, at spawn).
pub fn set_name(p: Word, at: Word) {
    procinfo::set_name(Proc::at(p), at, PATH_MAX + 1)
}

// Process `child`, new, gets its descriptors from process `parent` (the Rust's
// mm.rs, at spawn).
pub fn desc_inherit(child: Word, parent: Word) {
    desc::inherit(Proc::at(child), Proc::at(parent))
}

// The record of process `pid` if `p` holds its call, else 0 (the Rust's mm.rs).
pub fn client_of(p: Word, pid: Word) -> Word {
    match ipc::client_of(Proc::at(p), pid) {
        Some(c) => c.addr(),
        None => 0,
    }
}

// Copy `n` trytes from `at` in process `src` to `to` in process `dst`, which
// the Rust's mm.rs has found to be there.
pub fn copy_mem(src: Word, at: Word, dst: Word, to: Word, n: Word) {
    let r = ipc::copy_mem(Proc::at(src), at, Proc::at(dst), to, n);
    debug_assert(r == 0);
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
