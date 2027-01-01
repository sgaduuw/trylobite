# A program for bin/asm to assemble (tests/test_asm.py): it says a line and
# exits with 7.

        .include "../lib/layout.s"
        .section program, V_USER, V_USER
        .gp   USER_GP
_start: la    a0, line
        li    a1, line_end - line
        call  say
        li    a0, SYS_EXIT
        li    a1, 7
        sys

        .include "../lib/say.s"

line:   .ascii "assembled here\n"
line_end:
