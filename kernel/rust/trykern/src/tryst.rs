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
    /// Process `p` sleeps until the time in its saved a1 and a2.
    #[link_name = "k$sleeps"]
    pub safe fn sleeps(p: Proc);
    /// Process `p` has an alarm set (`Proc::set_alarm`).
    #[link_name = "k$alarmed"]
    pub safe fn alarmed(p: Proc);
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
}
