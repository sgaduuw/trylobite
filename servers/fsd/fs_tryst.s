# What the Tryst file server (tryst/fsd, built into fsd-tryst.s by
# tools/server.py --tryst) takes of its host: the section is code and
# data with no start code, and calls tryst_panic where a Tryst panic or a
# failed check stops it (detrytus docs/tryst.md, section 28). The
# Rust server has its own, abort, in lib/rust-sys.s. Included by
# fsd-impl.s only when FSD_IMPL is tryst, so the Rust build has none of
# it.
#
# tryst_panic(message, length): ends the server as a Rust panic does,
# with the same exit code, which init reads as a fault to start it
# again. The message has nowhere to go: the server has no console.
# Takes no stack.
#
# The name is bare, not under the server's prefix (fs$) as the section's
# own are: the compiler's panic calls tryst_panic by that name and the
# host supplies it (detrytus docs/tryst.md, section 28). A second Tryst
# section in the same image would call this one, and a second host
# definition of it would clash on the label, since an image has one
# symbol table.
#
# The Rust reaches the kernel through lib/rust-sys.s, which the Tryst
# build leaves out: a Tryst word is a whole register, so the call needs
# no words at tp on the way in. fs_syscall is the extern fn
# tryst/fsd/sys.tst names in its place; fs_tmove and fs_tfill, the
# others, are in fs_tcopy.s, which fsd-impl.s includes after this.

        .compress

tryst_panic:
        li    a1, RUST_PANIC
        li    a0, SYS_EXIT
        sys

# fs_syscall(n, a, b, c, d, e): system call n with a to e in a1 to a5:
# its a0, and a0 to a5 left in the six words at tp (fs_sysw, which
# fsd.s points tp at), where sys.tst's `more` reads what a call gives
# back past a0. One a caught signal cut short (E_INTR) had not
# happened, so it is made again from t0 to t5, which the kernel keeps:
# a descriptor call (SYS_IOCALL) comes back with its registers made a
# SYS_CALL's, so a1 to a5 will not do. Clobbers t0 to t6.
fs_syscall:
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
        sw    a0, 0(tp)
        sw    a1, 3(tp)
        sw    a2, 6(tp)
        sw    a3, 9(tp)
        sw    a4, 12(tp)
        sw    a5, 15(tp)
        ret

        .nocompress
