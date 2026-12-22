# Start code for a Tryst program: tools/fs.py includes include/layout.s,
# this file and then the program, which `detrytus tryst --section prog`
# wrote with no start code of its own (detrytus docs/tryst.md, section 28).
#
# spawnw starts a process at V_USER with a0 = argc, a1 = argv, gp =
# USER_GP and sp below its arguments, which is already the call
# run(argc, argv): the root's `pub fn run`, prog$run here. (Not `main`,
# which Tryst keeps for a program on the bare machine, with no
# parameters.) What run returns is the exit code. a2, the environment's
# block, is kept for tst_environ.

        .section program, V_USER, V_USER
        .gp   USER_GP                  # set by spawnw
_start: la    t0, tst$environ
        sw    a2, 0(t0)
        call  prog$run
        mv    a1, a0
        li    a0, SYS_EXIT
        sys

# tst_environ(): the environment's block, as spawnw left it
# (tryst/trystd/env.tst).
tst_environ:
        la    t0, tst$environ
        lw    a0, 0(t0)
        ret

        .align 1
tst$environ: .word 0

        .include "tryst-sys.s"
        .include "fs.s"
