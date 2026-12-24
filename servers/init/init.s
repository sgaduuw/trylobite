# Program 0 of shell.s: init, the one program the kernel starts. It is
# written in Tryst (tryst/init, whose lib.tst says what it does), which
# tools/server.py builds into servers/init/init-tryst.s, a section with no
# start code: this file is the start code and what the section takes of its
# host, and includes the section after them.
#
# Not a program on its own: a build includes it in a program's section, and
# says which program of its image each server is (INIT_FSD and the rest,
# shell.s). Every label here starts with init, and every one the section
# defines or panics through with init$, since a build has one symbol table.

        .compress
        .gp   USER_GP

# Start, with how to boot in a0 (rk_spawn_init, mm.rs): a stack below the
# image, in the lower half of its first page (tools/server.py fits the
# deepest call in it), and init's entry, which never returns.
init:   li    sp, USER_SP
        call  init$init_main

# init$tryst_panic(message, length): where a Tryst panic or a failed check
# stops init (detrytus docs/tryst.md, section 28): it faults, where an exit
# would look like the shell's, whose code init exits with. Nobody starts init
# again: the kernel shuts the machine down (docs/kernel.md, When init dies).
# Takes no stack.
init$tryst_panic:
        la    a1, init_panicked
        li    a0, SYS_PUTS
        sys
        brk

# init_sys(n, a, b, c, out): system call n with a, b and c in its a1 to a3:
# its a0, and its a1 and a2 in the two words at out. The kernel keeps t0.
init_sys:
        mv    t0, a4
        sys
        sw    a1, 0(t0)
        sw    a2, 3(t0)
        ret

# init_nap(ticks): sleep that long. The clock is read high, low, high until
# the high word held, so that the two agree; a low word past the largest
# word wraps, and carries into the high.
init_nap:
1:      csrr  a2, timeh
        csrr  t0, time
        csrr  t1, timeh
        bne   a2, t1, 1b
        add   a1, t0, a0
        bge   a1, t0, 2f
        addi  a2, a2, 1
2:      li    a0, SYS_SLEEP
        sys
        ret

# The program each server is, in the order of tryst/init/servers.tst, and
# the shell's, or 0 for /bin/sh.
init_programs:
        .word INIT_CONSD, INIT_DISKD, INIT_FSD, INIT_PIPED, INIT_NETD, INIT_IPD
        .word INIT_SH
        .nocompress

        .include "init-tryst.s"
init_panicked:
        .string "init: panic\n"
init_end:
        .assert init_end <= V_USER + 9842, "init's image outgrew its page: say IMAGE_PAGES, as fsd.s does"
