# The kernel lock. A hart takes it once a trap has saved the process's
# registers and gives it back just before returning to a process, so only
# one hart at a time runs kernel code: it guards the process table, the
# page allocator, the console and the rest of kernel data. The kernel is
# small and short-running, so one lock costs little.
#
# The lock word says which hart holds it, its tables entry plus one (1 to
# NHART), or 0 when free, so a hart that takes it twice, or gives it while
# another holds it, panics rather than deadlocking or letting two run.
# Each hart has its own kernel stack (kernel/data.s): none is shared.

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
        addi  t4, tp, HART_MAX + 1     # t4: this hart, as the word says it
1:      lr    t1, (t0)
        beqz  t1, 2f
        beq   t1, t4, lock_twice       # ours already: waiting would never end
        bnez  t3, 3f
        csrr  t3, time                 # the first time it finds it held
3:      wrs   zero                     # held: sleep until it is written
        j     1b
2:      sc.aq t1, t4, (t0)             # 0: ours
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

# klock_give: let the lock go; this hart must hold it. Clobbers t0, t1.
klock_give:
        lw    t0, klock
        addi  t1, tp, HART_MAX + 1
        bne   t0, t1, lock_not_ours
        la    t0, klock
        amoswap.rl zero, zero, (t0)
        ret

# kunlock, krelock: klock_give and klock_take for the kernel's Tryst, around
# a copy made without the lock (ipc.tst, copy_call). krelock gives the ticks
# it waited in a0. kunlock waits copy_hold steps after it gives the lock, 0
# but in tests, so that another hart may act in the copy's window.
# Neither takes a frame: ra waits in t5, which klock_give and klock_take
# leave alone (and their panics never return).
kunlock:
        mv    t5, ra
        call  klock_give
        lw    t0, copy_hold
1:      blez  t0, 2f
        addi  t0, t0, -1
        j     1b
2:      mv    ra, t5
        ret

krelock:
        mv    t5, ra
        call  klock_take
        mv    a0, t1
        mv    ra, t5
        ret

# A take of the lock this hart holds, or a give of one it does not: a
# kernel bug, so say which and power off, as a panic does (kernel/rt.s).
lock_twice:
        la    a0, msg_locktwice
        j     1f
lock_not_ours:
        la    a0, msg_locknot
1:      call  kputs
        li    a0, 99
        j     halt
        .nocompress
