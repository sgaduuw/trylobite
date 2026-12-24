# devprobe: a program of /etc/init that says whether it holds a device's
# grant, for init's tests (tests/test_init.py).

        .include "../include/layout.s"
        .section devprobe, V_USER, V_USER

devprobe:
        li    a0, SYS_FDFLAGS
        li    a1, DEV_FD
        li    a2, 0
        sys
        li    t0, E_BADF
        la    a1, 2f
        beq   a0, t0, 1f
        la    a1, 3f
1:      li    a0, SYS_PUTS
        sys
        li    a0, SYS_EXIT
        li    a1, 0
        sys
2:      .string "no grant\n"
3:      .string "holds a grant\n"
