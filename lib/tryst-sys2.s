# tst_sys2(n, a, b, c, at): system call n with a, b and c in a1 to a3 and
# 0 in a4 and a5, its a1 to a3 left in the three words at `at`: its a0.
# Made again after E_INTR, as tst_sys (lib/tryst-sys.s) is, from t0 to t4,
# which the kernel keeps. tools/fs.py adds this to a Tryst program that
# makes such a call.

        .compress
tst_sys2:
        mv    t0, a0
        mv    t1, a1
        mv    t2, a2
        mv    t3, a3
        mv    t4, a4
1:      mv    a0, t0
        mv    a1, t1
        mv    a2, t2
        mv    a3, t3
        li    a4, 0
        li    a5, 0
        sys
        li    t6, E_INTR
        beq   a0, t6, 1b
        sw    a1, 0(t4)
        sw    a2, 3(t4)
        sw    a3, 6(t4)
        ret
