# nomemd: a device whose every read runs out of memory, for
# tests/test_httpd.py: it registers its grant (DEV_FD) readable by all,
# with a size past what httpd keeps whole, so that httpd reads it a
# piece at a time, and answers each read E_NOMEM, as fsd does when it has
# no page for a block's window. A write is E_INVAL. Raw calls, not
# trystd's device::serve, which has no size to register.

        .include "../include/layout.s"
        .section nomemd, V_USER, V_USER

nomemd: li    a0, SYS_IOCALL
        li    a1, DEV_FD
        li    a2, IO_MKDEV
        li    a3, 292                  # 0o444
        li    a4, 1000000
        sys
        bnez  a0, 8f
        li    a0, SYS_CLOSE
        li    a1, DEV_FD
        sys
1:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, 1b               # a notice: a descriptor closed
        mv    s1, a0
        li    t0, PASSED
        bne   a1, t0, 2f
        li    a0, SYS_GIVE             # an open, from the file server
        mv    a1, s1
        li    a2, 0
        sys
        mv    a2, a0
        j     9f
2:      li    a2, E_NOMEM
        li    t0, IO_READ
        beq   a1, t0, 9f
        li    a2, E_INVAL
9:      li    a0, SYS_REPLY
        mv    a1, s1
        sys
        j     1b
8:      mv    a1, a0                   # not registered: exit with why
        li    a0, SYS_EXIT
        sys
