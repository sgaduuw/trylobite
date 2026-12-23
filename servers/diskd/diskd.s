# The disk server: the block device's driver, as a process. It is written
# in Tryst (tryst/diskd, whose lib.tst says what it does), which
# tools/server.py builds into servers/diskd/diskd-tryst.s, a section with
# no start code: this file is the start code and what the section takes
# of its host, and includes the section after them.
#
# Not a program on its own: a build includes it in a program's section.
# Every label here starts with dk_, and every one the section defines or
# panics through with dk$, since a build has one symbol table.

        .compress
        .gp   USER_GP

# Start: a stack below the image, in the lower half of its first page
# (tools/server.py fits the deepest call in it), and the server's entry,
# which never returns.
dk_main:
        li    sp, USER_SP
        call  dk$diskd_main

# dk$tryst_panic(message, length): where a Tryst panic or a failed check
# stops the server (detrytus docs/tryst.md, section 28). It ends as a
# Rust panic does, with the same exit code, which init reads as a fault
# to start it again. The message has nowhere to go: the server has no
# console. Takes no stack.
dk$tryst_panic:
        li    a1, RUST_PANIC
        li    a0, SYS_EXIT
        sys

# dk_receive(out): the next message (SYS_RECEIVE): its a0, and its a1 to
# a5 in the five words at out.
dk_receive:
        mv    t0, a0
        li    a0, SYS_RECEIVE
        sys
        sw    a1, 0(t0)
        sw    a2, 3(t0)
        sw    a3, 6(t0)
        sw    a4, 9(t0)
        sw    a5, 12(t0)
        ret

# The two accesses that hand the disk's pages and its scatter list over, each with
# its fence: a device reads and writes RAM for a command, and only a fence
# orders a hart's own RAM accesses against its registers (detrytus isa.md
# 5.5, platform.md Ordering). They are here since Tryst has no fence of
# its own for device accesses.
#
# dk_command(register, value): give the device a command, after every
# access to RAM before it.
dk_command:
        fence rw, o
        sw    a1, 0(a0)
        ret

# dk_status(register): how a command went, before every access to RAM
# after it.
dk_status:
        lw    a0, 0(a0)
        fence i, rw
        ret
        .nocompress

        .include "diskd-tryst.s"
dk_end:
        .assert dk_end <= V_USER + 9842, "diskd's image outgrew its page: say IMAGE_PAGES, as fsd.s does"
