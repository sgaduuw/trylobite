# The IP server: the first layer of the network stack above the network
# server, speaking ARP, ICMP echo, UDP and TCP over IPv4 for the calls of
# IP_PROTOCOL (docs/kernel.md). It is written in Tryst (tryst/ipd, whose
# lib.tst says what it does), which tools/server.py builds into
# servers/ipd/ipd-tryst.s, a section with no start code: this file is the
# start code and what the section takes of its host, and includes the
# section after them. It replaced the Rust server behaviour for
# behaviour (#385).
#
# Not a program on its own: a build includes it in a program's section.
# Its image may take more than one page, which its first word says
# (IMAGE_PAGES), so the build starts the next program's section IP_PAGES
# pages after this one's. Every label here starts with ip_, and every one
# the section defines or panics through with ip$, since a build has one
# symbol table.

        .org  V_USER + IMAGE_PAGES     # how many pages the image takes
        .word IP_PAGES
        .org  V_USER

        .compress
        .gp   USER_GP

# Start: a stack below the image, and the server's entry, which never
# returns. The store into the lowest word of leaf page -IP_STACK_PAGES
# faults once, and the kernel maps every stack page down to it (space.tst):
# the pages tools/server.py fits the deepest call in are all there before
# the first call, so none is taken while one is served, when the kernel
# might have none left to give.
ip_main:
        li    sp, USER_SP
        li    t0, V_USER - 9840 - IP_STACK_PAGES * PAGE
        sw    zero, 0(t0)
        call  ip$ipd_main

# ip$tryst_panic(message, length): where a Tryst panic or a failed check
# stops the server (detrytus docs/tryst.md, section 28). It ends as a
# Rust panic does, with the same exit code, which init reads as a fault
# to start it again. The message has nowhere to go: the server has no
# console. Takes no stack.
ip$tryst_panic:
        li    a1, RUST_PANIC
        li    a0, SYS_EXIT
        sys

# ip_receive(out): the next message (SYS_RECEIVE): its a0, and its a1 to
# a5 in the five words at out.
ip_receive:
        mv    t0, a0
        li    a0, SYS_RECEIVE
        sys
        sw    a1, 0(t0)
        sw    a2, 3(t0)
        sw    a3, 6(t0)
        sw    a4, 9(t0)
        sw    a5, 12(t0)
        ret

# ip_sys2(n, a, b, out): system call n with a and b in a1 and a2, and 0
# in a3 to a5, as the Rust's trysys passed the words it was not given:
# its a0, and its a1 and a2 in the two words at out.
ip_sys2:
        mv    t0, a3
        li    a3, 0
        li    a4, 0
        li    a5, 0
        sys
        sw    a1, 0(t0)
        sw    a2, 3(t0)
        ret

# ip_thread(arg, stack): SYS_THREAD at ip_tentry, with sp at stack and
# a0 arg, and tp 0: the thread's number, or why not. ip_tentry calls the
# section's sender (lib.tst), which never returns; if it did, the thread
# would end alone, as trystd's lib/tryst-thread.s does.
ip_thread:
        mv    a3, a0
        mv    a2, a1
        la    a1, ip_tentry
        li    a4, 0
        li    a0, SYS_THREAD
        sys
        ret
ip_tentry:
        call  ip$sender
        mv    a1, a0
        li    a0, SYS_TEXIT
        sys
1:      j     1b                       # it never returns here

# ip_now(out): the clock, read high, low, high until the high word held,
# so that the two agree: the low word at out, the high one at out + 3.
ip_now:
1:      csrr  t1, timeh
        csrr  t0, time
        csrr  t2, timeh
        bne   t1, t2, 1b
        sw    t0, 0(a0)
        sw    t1, 3(a0)
        ret

# ip_time(): the clock's low word alone.
ip_time:
        csrr  a0, time
        ret
        .nocompress

        .include "ipd-tryst.s"
ip_end: .word 0                        # where the image ends
        .equ  IP_PAGES, 1 + (ip_end - V_USER - 9841 + PAGE - 1) / PAGE
        .assert IP_PAGES <= 1 + LEAF_HALF, "the IP server's image takes more pages than an address space has"
