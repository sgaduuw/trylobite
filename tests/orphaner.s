# orphaner: a program of /etc/init that leaves an orphan in its process
# group, for init's tests (tests/test_init.py): it starts program 10 of
# the image, which starts program 11 and exits, reaps it, and stays.

        .include "../include/layout.s"
        .section orphaner, V_USER, V_USER

orphaner:
        li    a0, SYS_SPAWN
        li    a1, 10
        sys
        mv    a1, a0
        li    a0, SYS_WAIT
        sys
1:      li    a0, SYS_RECEIVE
        sys
        j     1b
