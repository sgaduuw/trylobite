# tst_receive(at): SYS_RECEIVE, its a1 to a5, a call's four words and the
# caller's process, left at `at`: its a0, whose call. Made again after E_INTR, as tst_sys
# (lib/tryst-sys.s) is. tools/fs.py adds this to a Tryst program that calls
# it: a server.

        .compress
tst_receive:
        mv    t0, a0                   # the kernel keeps it
1:      li    a0, SYS_RECEIVE
        sys
        li    t1, E_INTR
        beq   a0, t1, 1b
        sw    a1, 0(t0)
        sw    a2, 3(t0)
        sw    a3, 6(t0)
        sw    a4, 9(t0)
        sw    a5, 12(t0)
        ret
