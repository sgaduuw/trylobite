# leaver: a program of /etc/init that leaves the process group init gave
# it, for init's tests (tests/test_init.py): it starts program 10 of the
# image, gives it a group of its own, joins that, and stays.

        .include "../include/layout.s"
        .section leaver, V_USER, V_USER

leaver: li    a0, SYS_SPAWN
        li    a1, 10
        sys
        mv    s0, a0
        li    a0, SYS_SETPGRP
        mv    a1, s0
        li    a2, PGRP_NEW
        li    a3, 0
        sys
        li    a0, SYS_SETPGRP
        li    a1, FOR_SELF
        mv    a2, s0
        li    a3, 0
        sys
        bnez  a0, 2f                   # still in it: fault, which init says
1:      li    a0, SYS_RECEIVE
        sys
        j     1b
2:      lw    t0, 0(zero)
