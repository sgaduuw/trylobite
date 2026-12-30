# System calls, and ending a process. syscall.tst chooses the routine for
# each number and runs it; the routine leaves the result in the caller's
# saved a0 and says what comes next: 0 the caller goes on, 1 it sleeps, 2 it
# has ended, 3 it yields. The outcome alone decides: a sleeper may already be
# another hart's to wake and run, once the kernel lock is split, so nothing
# here reads its record again.
# Every call runs on the kernel's page table (ktrap): once the kernel lock is
# split (#234) a thread may end on another hart, and free its process's
# tables, while this one is in the kernel.
#
# A call in free_calls (kernel/data.s) runs without K, s1 = 1 (ktrap,
# retry), and takes K after it, for what follows: resume, pick, release and
# schedule are still K's (design 7, C2). Its wait for K is the thread's if
# it goes on (resume's lfold), ends or yields (krelock), and the hart's alone
# if it sleeps: another hart may run the thread by then (design 5.2).

        .compress
on_syscall:
        csrr  t0, stval                # the instruction after the sys: tpc + 3
        sw    t0, PCB_PC(s0)           # is wrong when the sys is in a bundle
syscall_again:                         # resume runs a call again (retry)
        csrr  t0, ptbr
        li    t1, PTBR_BOOT
        bne   t0, t1, user_table
        mv    a0, s0
        call  k$on_syscall
        beqz  s1, 3f
        mv    s2, a0                   # the outcome, past the take
        bnez  s2, 1f
        call  klock_take               # it goes on: resume folds the wait
        j     resume                   # into it, as for any trap
1:      li    t0, 1
        mv    a0, s0
        bne   s2, t0, 2f
        li    a0, 0                    # it sleeps: not its wait to count
2:      call  krelock                  # it sleeps, ends or yields: folded now
        mv    a0, s2
3:      beqz  a0, resume
        li    t0, 1
        beq   a0, t0, pick             # it sleeps
        li    t0, 3
        beq   a0, t0, schedule         # it yields

# release: end the process in s0, return its pages, and bury it
# (wait.tst). Its saved a0 and a1 say how it ended. The kernel is on its own
# page table already (ktrap): freeing a page writes the free-list link into
# its centre word, which in a root table is entry 0, and done while that
# table is live the next walk would read garbage. Then pick: the record is
# buried, and may be another hart's to claim. Does not return.
release:
        mv    a0, s0
        call  k$release
        j     pick

# kfree_call: a0 = a system call's number, any word the caller left; a0 =
# 1 if it runs without K (free_calls), else 0. A leaf: clobbers t0 and t1.
kfree_call:
        addi  t0, a0, -SYS_IOCALL
        li    a0, 0
        bltz  t0, 1f
        li    t1, 9                    # free_calls' words
        bge   t0, t1, 1f
        shi   t0, t0, 1                # a word is three trytes
        la    t1, free_calls
        add   t1, t1, t0
        lw    a0, 0(t1)
1:      ret

# A system call on a process's page table: a kernel bug (see above), so say
# so and power off, as a panic does (kernel/rt.s).
user_table:
        la    a0, msg_usertable
        call  kputs
        li    a0, 99
        j     halt
        .nocompress
