//! What the Rust calls of the kernel's Tryst part (tryst/kernel/lib.tst,
//! whose entries these are), while both exist. Only a record's address or
//! a number from 0 to 2^31 - 1 may cross, as a Proc or an i32: a `Word` is
//! two registers here and one there.

use crate::proc::Proc;
use crate::word::Word;

unsafe extern "C" {
    /// A stage of the shutdown begins: DOWN_WAIT ticks from now the clock
    /// calls rk_down_late (down.rs).
    #[link_name = "k$down_waits"]
    pub safe fn down_waits();
    #[link_name = "k$post"]
    safe fn k_post(q: Proc, sig: usize);
    /// Thread `p` went to sleep in a system call with PCB_SIGNOTE set: wake
    /// it if a signal cuts the call short.
    #[link_name = "k$interrupt_sleeper"]
    pub safe fn interrupt_sleeper(p: Proc);
    /// Process `p`'s stack is to reach `pages` pages below its own page: 1, or 0.
    #[link_name = "k$grow_stack"]
    pub safe fn grow_stack(p: Proc, pages: usize) -> i32;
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
    #[link_name = "k$sys_conout"]
    pub safe fn sys_conout(p: Proc);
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
    #[link_name = "k$sys_thread"]
    pub safe fn sys_thread(p: Proc);
    #[link_name = "k$sys_gettid"]
    pub safe fn sys_gettid(p: Proc);
    #[link_name = "k$sys_sigaction"]
    pub safe fn sys_sigaction(p: Proc);
    #[link_name = "k$sys_sigmask"]
    pub safe fn sys_sigmask(p: Proc);
    #[link_name = "k$sys_sigreturn"]
    pub safe fn sys_sigreturn(p: Proc);
    #[link_name = "k$sys_spawn"]
    pub safe fn sys_spawn(p: Proc);
    #[link_name = "k$sys_spawnw"]
    pub safe fn sys_spawnw(p: Proc);
    #[link_name = "k$sys_spawnas"]
    pub safe fn sys_spawnas(p: Proc);
    #[link_name = "k$sys_loadw"]
    pub safe fn sys_loadw(p: Proc);
    #[link_name = "k$sys_environ"]
    pub safe fn sys_environ(p: Proc);
    #[link_name = "k$sys_window"]
    pub safe fn sys_window(p: Proc);
    #[link_name = "k$sys_brk"]
    pub safe fn sys_brk(p: Proc);
    #[link_name = "k$sys_phys"]
    pub safe fn sys_phys(p: Proc);
    #[link_name = "k$sys_getcred"]
    pub safe fn sys_getcred(p: Proc);
    #[link_name = "k$sys_setuid"]
    pub safe fn sys_setuid(p: Proc);
    #[link_name = "k$sys_setgid"]
    pub safe fn sys_setgid(p: Proc);
    #[link_name = "k$sys_setgroups"]
    pub safe fn sys_setgroups(p: Proc);
    /// RELEASE (2) if `p` ends, else RESUME.
    #[link_name = "k$sys_texit"]
    pub safe fn sys_texit(p: Proc) -> i32;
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
    #[link_name = "k$sys_join"]
    pub safe fn sys_join(p: Proc) -> i32;
    #[link_name = "k$sys_futex"]
    pub safe fn sys_futex(p: Proc) -> i32;
}

/// Send signal `sig` to process `q`.
pub fn post(q: Proc, sig: Word) {
    k_post(q, sig as usize);
}
