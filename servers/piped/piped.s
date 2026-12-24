# The pipe server: pipes, as a process. It is written in Tryst
# (tryst/piped, whose lib.tst says what it does), which tools/server.py
# builds into servers/piped/piped-tryst.s, a section with no start code:
# this file is the start code and what the section takes of its host, and
# includes the section after them.
#
# Not a program on its own: a build includes it in a program's section.
# Every label here starts with pp_, and every one the section defines or
# panics through with pp$, since a build has one symbol table.

        .compress
        .gp   USER_GP

# Start: a stack below the image, in the lower half of its first page
# (tools/server.py fits the deepest call in it), and the server's entry,
# which never returns.
pp_main:
        li    sp, USER_SP
        call  pp$piped_main

# pp$tryst_panic(message, length): where a Tryst panic or a failed check
# stops the server (detrytus docs/tryst.md, section 28). It ends as a
# Rust panic does, with the same exit code, which init reads as a fault
# to start it again. The message has nowhere to go: the server has no
# console. Takes no stack.
pp$tryst_panic:
        li    a1, RUST_PANIC
        li    a0, SYS_EXIT
        sys

# pp_receive(out): the next message (SYS_RECEIVE): its a0, and its a1 to
# a5 in the five words at out.
pp_receive:
        mv    t0, a0
        li    a0, SYS_RECEIVE
        sys
        sw    a1, 0(t0)
        sw    a2, 3(t0)
        sw    a3, 6(t0)
        sw    a4, 9(t0)
        sw    a5, 12(t0)
        ret
        .nocompress

        .include "piped-tryst.s"
pp_end:
        .assert pp_end <= V_USER + 9842, "piped's image outgrew its page: say IMAGE_PAGES, as fsd.s does"
