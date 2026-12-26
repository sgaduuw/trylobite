# System calls, and ending a process. syscall.tst chooses the routine for
# each number and runs it; the routine leaves the result in the caller's
# saved a0 and says what comes next: 0 the caller goes on, 1 it sleeps, 2 it
# has ended, 3 it yields. The outcome alone decides: a sleeper may already be
# another hart's to wake and run, once the kernel lock is split, so nothing
# here reads its record again.
# Every call runs on the kernel's page table (ktrap): once the kernel lock is
# split (#234) a thread may end on another hart, and free its process's
# tables, while this one is in the kernel.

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
        beqz  a0, resume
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

# A system call on a process's page table: a kernel bug (see above), so say
# so and power off, as a panic does (kernel/rt.s).
user_table:
        la    a0, msg_usertable
        call  kputs
        li    a0, 99
        j     halt
        .nocompress
