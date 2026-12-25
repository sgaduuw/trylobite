//! What the Rust calls of the kernel's Tryst part (tryst/kernel/lib.tst,
//! whose entries these are), while both exist. Only a record's address or
//! a number from 0 to 2^31 - 1 may cross, as a Proc or an i32: a `Word` is
//! two registers here and one there.

use crate::proc::Proc;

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
    /// ... and these say whether `p` blocks: SCHEDULE (1), else RESUME (0).
    #[link_name = "k$sys_lookup"]
    pub safe fn sys_lookup(p: Proc) -> i32;
    #[link_name = "k$sys_sleep"]
    pub safe fn sys_sleep(p: Proc) -> i32;
    #[link_name = "k$sys_wait"]
    pub safe fn sys_wait(p: Proc) -> i32;
    #[link_name = "k$sys_waitpid"]
    pub safe fn sys_waitpid(p: Proc) -> i32;
}
