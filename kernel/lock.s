# The kernel lock. A hart takes it once a trap has saved the process's
# registers and gives it back just before returning to a process, so only
# one hart at a time runs kernel code: it guards the process table, the
# page allocator, the console and the rest of kernel data. The kernel is
# small and short-running, so one lock costs little.
#
# The kernel stack is kernel data too: the harts share one, used only by
# the hart holding the lock. Nothing touches it before klock_take.

        .compress
# klock_take: wait until this hart holds the lock. While another hart
# holds it, this one sleeps in wrs on the reserved lock word instead of
# spinning; the holder's store in klock_give breaks the reservation and
# wakes it. A release between the lr and the wrs has broken the
# reservation already, so wrs returns at once and no wake-up is lost.
#
# sie is cleared while waiting: a pending enabled interrupt ends a wrs,
# and a hart entering on a timer trap has its timer pending until
# on_timer, under the lock, moves stimecmp on. Interrupts are off in the
# kernel anyway, so sie only decides what ends a wait.
#
# A take that finds the lock free reads no clock. One that has to wait adds
# the ticks it waited to this hart's hart_lock (hartinfo's HI_LOCK), once
# it holds the lock, so the word is only written under it, and leaves them
# in t1 for ktrap to add to the process it waited for (PCB_TLOCK): 0 if it
# did not wait, as the sc that took the lock left it. tp must be the
# hart's number, as it is at every call. Clobbers t0..t4.
klock_take:
        li    t1, 0                    # csrw from zero would only read
        csrrw t2, sie, t1
        la    t0, klock
        li    t3, 0                    # t3: when it began to wait, 0 if not
1:      lr    t1, (t0)
        beqz  t1, 2f
        bnez  t3, 3f
        csrr  t3, time                 # the first time it finds it held
3:      wrs   zero                     # held: sleep until it is written
        j     1b
2:      li    t1, 1
        sc.aq t1, t1, (t0)             # 0: ours
        bnez  t1, 1b
        csrw  sie, t2
        beqz  t3, 4f
        csrr  t1, time
        sub   t1, t1, t3               # the ticks it waited
        addi  t4, tp, HART_MAX
        shi   t4, t4, 1
        la    t2, hart_lock
        add   t2, t2, t4
        lw    t4, 0(t2)
        add   t4, t4, t1
        sw    t4, 0(t2)
4:      ret

# klock_give: let the lock go. Clobbers t0.
klock_give:
        la    t0, klock
        amoswap.rl zero, zero, (t0)
        ret
        .nocompress
