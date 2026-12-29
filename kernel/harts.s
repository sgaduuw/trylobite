# Harts: a hart the platform asked to go leaves here. Starting harts,
# hot-plug events and waking an idle hart are the Tryst's
# (tryst/kernel/harts.tst).

        .compress
# hart_leave: this hart was asked to go (pick found its leaving entry
# set). Whatever it ran is back in the table, so hand that to a waiting
# hart, let the lock go and stop. Does not return.
hart_leave:
        addi  a0, tp, HART_MAX         # its entry: no longer leaving, nor
        call  k$hart_leaves            # awake, and an idle hart rung (harts.tst)
        la    a0, msg_hart
        call  kputs
        mv    a0, tp
        call  kputn
        la    a0, msg_left
        call  kputs
        call  kflush
        call  klock_give
        li    t0, -1
        li    t1, V_HART
        fence w, o                     # its last counters before the stop
        sw    t0, HC_CONTROL(t1)       # the hart stops here (isa.md 5.6)
1:      j     1b
        .nocompress
