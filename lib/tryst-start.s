# Start code for a Tryst program: tools/fs.py includes include/layout.s,
# this file and then the program, which `detrytus tryst --section prog`
# wrote with no start code of its own (detrytus docs/tryst.md, section 28).
#
# spawnw starts a process at V_USER with a0 = argc, a1 = argv, gp =
# USER_GP and sp below its arguments, which is already the call
# run(argc, argv): the root's `pub fn run`, prog$run here. (Not `main`,
# which Tryst keeps for a program on the bare machine, with no
# parameters.) What run returns is the exit code.

        .section program, V_USER, V_USER
        .gp   USER_GP                  # set by spawnw
_start: call  prog$run
        mv    a1, a0
        li    a0, SYS_EXIT
        sys

        .include "tryst-sys.s"
        .include "fs.s"
