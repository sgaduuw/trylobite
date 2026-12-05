# The IP server: the first layer of the network stack above the network
# server, speaking ARP, ICMP echo, UDP and TCP over IPv4 for the calls
# of IP_PROTOCOL (docs/kernel.md). It is Rust, user/rust/ipd, which
# tools/server.py translates into user/ipd-rust.s, which this file
# includes after the start code and runtime the Rust calls, as
# user/fsd.s does the file server's. It registers as "ip", protocol
# IP_PROTOCOL, once it has found "net", learned the interface's address
# and become its listener. It replaced a server in assembly, behaviour
# for behaviour (#189): "the assembly server" in its comments is that
# one, in the history.
#
# Not a program on its own: a build includes it in a program's section.
# Its image may take more than one page, which its first word says
# (IMAGE_PAGES), so the build starts the next program's section
# IP_PAGES pages after this one's. Every label here starts with ip_, and
# every one the translation defines with ip$, since a build has one
# symbol table.

        .equ  IP_I32_MASK, 4294967295  # 2^32 - 1
        .equ  IP_I32_SIGN, 2147483648  # 2^31

        .org  V_USER + IMAGE_PAGES     # how many pages the image takes
        .word IP_PAGES
        .org  V_USER

        .compress
        .gp   USER_GP

# Start: a stack below the image, and the Rust, which never returns.
# The store into the lowest word of leaf page -IP_STACK_PAGES faults
# once, and the kernel maps every stack page down to it (rk_fault): the
# pages tools/server.py fits the deepest call in are all there before
# the first call, so none is taken while one is served, when the kernel
# might have none left to give.
ip_main:
        li    sp, USER_SP
        li    t0, V_USER - 9840 - IP_STACK_PAGES * PAGE
        sw    zero, 0(t0)
        call  ip$ipd_main

# ip_exit(code): end, with code, an i32.
ip_exit:
        li    t0, IP_I32_SIGN
        bxor  a0, a0, t0
        sub   a1, a0, t0
        li    a0, SYS_EXIT
        sys

# A Rust abort: a panic. The server cannot go on.
ip$abort:
        li    a1, E_IO
        li    a0, SYS_EXIT
        sys

# ip_sys(n, a1, a2, a3, a4, a5): system call n, each argument an i32 the
# Rust holds as its unsigned value, made signed here: a0, as an i32.
# What the call left in a1 to a5 waits in ip_more_w for ip_more.
ip_sys:
        li    t0, IP_I32_SIGN
        bxor  a1, a1, t0
        sub   a1, a1, t0
        bxor  a2, a2, t0
        sub   a2, a2, t0
        bxor  a3, a3, t0
        sub   a3, a3, t0
        bxor  a4, a4, t0
        sub   a4, a4, t0
        bxor  a5, a5, t0
        sub   a5, a5, t0
        sys
        la    t0, ip_more_w
        sw    a1, 0(t0)
        sw    a2, 3(t0)
        sw    a3, 6(t0)
        sw    a4, 9(t0)
        sw    a5, 12(t0)
        li    t0, IP_I32_MASK
        band  a0, a0, t0
        ret

# ip_more(k): a1 (k = 0) to a5 (k = 4) as the last ip_sys left it, an i32.
ip_more:
        li    t0, 3
        mul   a0, a0, t0
        la    t0, ip_more_w
        add   t0, t0, a0
        lw    a0, 0(t0)
        li    t0, IP_I32_MASK
        band  a0, a0, t0
        ret

# ip_clock(out): the time of day, whole words: the seconds at out and
# the microseconds at out + 3.
ip_clock:
        mv    t1, a0
        li    a0, SYS_CLOCK
        sys
        sw    a0, 0(t1)
        sw    a1, 3(t1)
        ret

# ip_receive(out): wait for a call or a notice, and leave a0 to a5,
# whole words, at out to out + 15: an address a call carries may not fit
# an i32.
ip_receive:
        mv    t1, a0
        li    a0, SYS_RECEIVE
        sys
        sw    a0, 0(t1)
        sw    a1, 3(t1)
        sw    a2, 6(t1)
        sw    a3, 9(t1)
        sw    a4, 12(t1)
        sw    a5, 15(t1)
        ret

# ip_reply(to, w): answer the call of process to, an i32, with the four
# whole words at w to w + 9: a0, as an i32.
ip_reply:
        mv    t1, a1                   # t1: the words
        li    t0, IP_I32_SIGN
        bxor  a0, a0, t0
        sub   a1, a0, t0
        lw    a2, 0(t1)
        lw    a3, 3(t1)
        lw    a4, 6(t1)
        lw    a5, 9(t1)
        li    a0, SYS_REPLY
        sys
        li    t0, IP_I32_MASK
        band  a0, a0, t0
        ret

# ip_alarm(at): a NOTE_ALARM notice when the clock reaches the time whose
# low and high words are at at and at + 3: a0, as an i32.
ip_alarm:
        lw    a1, 0(a0)
        lw    a2, 3(a0)
        li    a3, ALARM_NOTICE
        li    a0, SYS_ALARM
        sys
        li    t0, IP_I32_MASK
        band  a0, a0, t0
        ret

# ip_tgetn(p, n, out): the number in the n trytes at p, big-endian, each
# read with its sign, as the assembly server's ip_getn read a client's
# datagram: a whole word at out, since four trytes that are not octets
# may give one past an i32. A Rust u8 load is only for trytes known to
# be octets.
ip_tgetn:
        li    t0, 0
1:      li    t1, 256
        mul   t0, t0, t1
        lt    t1, 0(a0)
        add   t0, t0, t1
        addi  a0, a0, 1
        addi  a1, a1, -1
        bnez  a1, 1b
        sw    t0, 0(a2)
        ret

# ip_tputn(p, v, n): write v, an i32, as n big-endian trytes at p with
# the assembly server's ip_putn: rem and div by 256 from the last, so
# that a v that is not n octets comes out as that server's would.
ip_tputn:
        li    t0, IP_I32_SIGN          # v, made signed
        bxor  a1, a1, t0
        sub   a1, a1, t0
        add   a0, a0, a2
1:      addi  a0, a0, -1
        li    t0, 256
        rem   t1, a1, t0
        st    t1, 0(a0)
        div   a1, a1, t0
        addi  a2, a2, -1
        bnez  a2, 1b
        ret

        .include "ip_sum.s"
        .include "ip_copy.s"
        .include "ip_rt.s"
        .nocompress

# Word-aligned buffers, which Rust cannot lay out itself (sys.rs).
ip_more_w:  .words 5                   # a1 to a5 of the last call
ip_words:   .words 6                   # a message's words, a time

        .include "ipd-rust.s"
ip_end: .word 0                        # where the image ends
        .equ  IP_PAGES, 1 + (ip_end - V_USER - 9841 + PAGE - 1) / PAGE
        .assert IP_PAGES <= 1 + LEAF_HALF, "the IP server's image takes more pages than an address space has"
