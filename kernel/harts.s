# Harts: a hart the platform asked to go leaves here. Starting harts,
# hot-plug events and waking an idle hart are the Tryst's
# (tryst/kernel/harts.tst).

        .compress
# hart_leave: this hart was asked to go (t0: its leaving entry). Whatever
# it ran is back in the table, so hand that to a waiting hart, let the
# lock go and stop. Does not return.
hart_leave:
        mv    s1, t0                   # it does not return: s1 is free
        la    t0, sched_lk             # leaving is SCHED's (sched.tst)
        li    t1, LOCK_SCHED
        call  ltake
        sw    zero, 0(s1)
        la    t0, sched_lk
        li    t1, LOCK_SCHED
        call  lgive
        la    a0, msg_hart
        call  kputs
        mv    a0, tp
        call  kputn
        la    a0, msg_left
        call  kputs
        call  k$wake_one
        call  kflush
        call  klock_give
        li    t0, -1
        li    t1, V_HART
        fence w, o                     # its last counters before the stop
        sw    t0, HC_CONTROL(t1)       # the hart stops here (isa.md 5.6)
1:      j     1b
        .nocompress
