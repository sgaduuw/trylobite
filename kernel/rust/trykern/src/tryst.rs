//! What the Rust calls of the kernel's Tryst part (tryst/kernel/lib.tst,
//! whose entries these are), while both exist. Only a record's address or
//! a number from 0 to 2^31 - 1 may cross, as a Proc or an i32: a `Word` is
//! two registers here and one there.

use crate::layout::NPROC;
use crate::proc::Proc;
use crate::word::{Word, addr};

unsafe extern "C" {
    /// Process `p` is ready: put it on the run queue.
    #[link_name = "k$enqueue"]
    pub safe fn enqueue(p: Proc);
    /// Take record `p` off the run queue and the sleepers' list.
    #[link_name = "k$unlist"]
    pub safe fn unlist(p: Proc);
    /// A stage of the shutdown begins: DOWN_WAIT ticks from now the clock
    /// calls rk_down_late (down.rs).
    #[link_name = "k$down_waits"]
    pub safe fn down_waits();
    /// Something is ready to run: ring a hart that waits for work.
    #[link_name = "k$wake_one"]
    pub safe fn wake_one();
    /// Process `p` has ended, and drives nothing now.
    #[link_name = "k$drv_ended"]
    pub safe fn drv_ended(p: Proc);
    /// Process `p` has ended, and its pages are free.
    #[link_name = "k$bury"]
    pub safe fn bury(p: Proc);
    /// Thread `pid` has ended: any names it registered go.
    #[link_name = "k$names_ended"]
    pub safe fn names_ended(pid: i32);
    /// Whether `p` drives a device: 1 or 0.
    #[link_name = "k$drives_any"]
    pub safe fn drives_any(p: Proc) -> i32;
    /// New process `c` joins the group its parent `par` chose for it.
    #[link_name = "k$join_group"]
    pub safe fn join_group(c: Proc, par: Proc);
    /// Process `c` has stopped (PCB_STOP): its parent hears of it.
    #[link_name = "k$stopped"]
    pub safe fn stopped(c: Proc);
    /// Name `p` after the string at `at`, which ends in a 0 within
    /// PATH_MAX + 1 trytes.
    #[link_name = "k$set_name"]
    pub fn set_name(p: Proc, at: *const u8);
    /// Thread `t` has ended: the servers hear of it, and calls to it fail.
    #[link_name = "k$ipc_ended"]
    pub safe fn ipc_ended(t: Proc);
    /// New process `child` gets its descriptors from process `parent`.
    #[link_name = "k$desc_inherit"]
    pub safe fn desc_inherit(child: Proc, parent: Proc);
    /// The record of process `pid` if `p` holds its call, else null.
    #[link_name = "k$client_of"]
    safe fn k_client_of(p: Proc, pid: usize) -> *mut u8;
    /// Copy `n` trytes from `from` in process `src` to `to` in process `dst`.
    #[link_name = "k$copy_mem"]
    safe fn k_copy_mem(src: Proc, from: *mut u8, dst: Proc, to: *mut u8, n: usize);
    /// System calls: each leaves its result in `p`'s saved a0.
    #[link_name = "k$sys_drive"]
    pub safe fn sys_drive(p: Proc);
    #[link_name = "k$sys_arm"]
    pub safe fn sys_arm(p: Proc);
    #[link_name = "k$sys_log"]
    pub safe fn sys_log(p: Proc);
    #[link_name = "k$sys_info"]
    pub safe fn sys_info(p: Proc);
    #[link_name = "k$sys_hartinfo"]
    pub safe fn sys_hartinfo(p: Proc);
    #[link_name = "k$sys_register"]
    pub safe fn sys_register(p: Proc);
    #[link_name = "k$sys_proc"]
    pub safe fn sys_proc(p: Proc);
    #[link_name = "k$sys_name"]
    pub safe fn sys_name(p: Proc);
    #[link_name = "k$sys_alarm"]
    pub safe fn sys_alarm(p: Proc);
    #[link_name = "k$sys_kill"]
    pub safe fn sys_kill(p: Proc);
    #[link_name = "k$sys_setpgrp"]
    pub safe fn sys_setpgrp(p: Proc);
    #[link_name = "k$sys_getpgrp"]
    pub safe fn sys_getpgrp(p: Proc);
    #[link_name = "k$sys_killpg"]
    pub safe fn sys_killpg(p: Proc);
    #[link_name = "k$sys_orphaned"]
    pub safe fn sys_orphaned(p: Proc);
    #[link_name = "k$sys_send"]
    pub safe fn sys_send(p: Proc);
    #[link_name = "k$sys_reply"]
    pub safe fn sys_reply(p: Proc);
    #[link_name = "k$sys_pass"]
    pub safe fn sys_pass(p: Proc);
    #[link_name = "k$sys_copyin"]
    pub safe fn sys_copyin(p: Proc);
    #[link_name = "k$sys_copyout"]
    pub safe fn sys_copyout(p: Proc);
    #[link_name = "k$sys_notify"]
    pub safe fn sys_notify(p: Proc);
    #[link_name = "k$sys_close"]
    pub safe fn sys_close(p: Proc);
    #[link_name = "k$sys_dup2"]
    pub safe fn sys_dup2(p: Proc);
    #[link_name = "k$sys_give"]
    pub safe fn sys_give(p: Proc);
    #[link_name = "k$sys_reserve"]
    pub safe fn sys_reserve(p: Proc);
    #[link_name = "k$sys_fill"]
    pub safe fn sys_fill(p: Proc);
    #[link_name = "k$sys_fdflags"]
    pub safe fn sys_fdflags(p: Proc);
    /// ... and these say whether `p` blocks: SCHEDULE (1), else RESUME (0).
    #[link_name = "k$sys_lookup"]
    pub safe fn sys_lookup(p: Proc) -> i32;
    #[link_name = "k$sys_sleep"]
    pub safe fn sys_sleep(p: Proc) -> i32;
    #[link_name = "k$sys_wait"]
    pub safe fn sys_wait(p: Proc) -> i32;
    #[link_name = "k$sys_waitpid"]
    pub safe fn sys_waitpid(p: Proc) -> i32;
    #[link_name = "k$sys_recv"]
    pub safe fn sys_recv(p: Proc) -> i32;
    #[link_name = "k$sys_call"]
    pub safe fn sys_call(p: Proc) -> i32;
    #[link_name = "k$sys_receive"]
    pub safe fn sys_receive(p: Proc) -> i32;
    #[link_name = "k$sys_read"]
    pub safe fn sys_read(p: Proc) -> i32;
    #[link_name = "k$sys_write"]
    pub safe fn sys_write(p: Proc) -> i32;
    #[link_name = "k$sys_iocall"]
    pub safe fn sys_iocall(p: Proc) -> i32;
}

/// Process `pid`, any word, if it waits for `p`'s reply.
pub fn client_of(p: Proc, pid: Word) -> Option<Proc> {
    if !(0..NPROC).contains(&pid) {
        return None;
    }
    let c = k_client_of(p, pid as usize);
    (!c.is_null()).then_some(Proc(c))
}

/// Copy `n` trytes from `from` in process `src` to `to` in process `dst`: all
/// of it is there, as the caller has checked, so no number is below 0.
pub fn copy_mem(src: Proc, from: Word, dst: Proc, to: Word, n: Word) {
    k_copy_mem(src, addr(from), dst, addr(to), n as usize);
}
