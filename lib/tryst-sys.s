# What a Tryst program takes of its host (detrytus docs/tryst.md, section
# 28): the system call, as the extern fn tryst/trystd/sys.tst names, and
# tryst_panic. Included by tryst-start.s.

        .compress

# tst_sys(n, a, b, c, d, e): system call n with a to e in a1 to a5: its
# a0. One a caught signal cut short (E_INTR) had not happened, so it is
# made again from t0 to t5, which the kernel keeps: a descriptor call
# (SYS_READ, SYS_WRITE) comes back with its registers made a SYS_CALL's,
# so a1 to a5 will not do. Clobbers t0 to t6.
tst_sys:
        mv    t0, a0
        mv    t1, a1
        mv    t2, a2
        mv    t3, a3
        mv    t4, a4
        mv    t5, a5
1:      mv    a0, t0
        mv    a1, t1
        mv    a2, t2
        mv    a3, t3
        mv    a4, t4
        mv    a5, t5
        sys
        li    t6, E_INTR
        beq   a0, t6, 1b
        ret

# tryst_panic(message, length): say the message on standard error, a
# line of its own, and end as a Rust program's panic does, with
# RUST_PANIC. Whether the write works changes nothing: the program ends.
# Takes no stack, which may be what ran out.
tryst_panic:
        mv    a2, a0
        mv    a3, a1
        li    a1, 2
        li    a0, SYS_WRITE
        sys
        li    a1, 2
        la    a2, tst$newline
        li    a3, 1
        li    a0, SYS_WRITE
        sys
        li    a1, RUST_PANIC
        li    a0, SYS_EXIT
        sys

        .nocompress

tst$newline:
        .tryte 10
        .align 1
