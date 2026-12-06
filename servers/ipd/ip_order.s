# The IP server's header fields, alone in a file so that a test can
# assemble them without the server (tests/test_ipd_order.py): servers/ipd/ipd.s
# includes them.

# ip_ngetn(p, n): the number in the n octets at p, 2 to 4, most
# significant first (Frame::get_n). bldnh and bldn read two and four
# octets in one instruction; three are one, then two. Clobber t0, t1.
ip_ngetn:
        li    t0, 4
        bne   a1, t0, 1f
        bldn  a0, 0(a0)
        ret
1:      li    t0, 2
        bne   a1, t0, 2f
        bldnh a0, 0(a0)
        ret
2:      lt    t1, 0(a0)                # three: the first, then two
        bldnh a0, 1(a0)
        li    t0, 65536
        mul   t1, t1, t0
        add   a0, a0, t1
        ret

# ip_nputn(p, v, n): write v, an i32 held as its unsigned value, as n
# octets at p, 2 to 4, most significant first (Frame::put_n): bstnh and
# bstn write two and four; three are the last two, then the first.
# Clobber t0, t1.
ip_nputn:
        li    t0, 4
        bne   a2, t0, 1f
        bstn  a1, 0(a0)
        ret
1:      li    t0, 2
        bne   a2, t0, 2f
        bstnh a1, 0(a0)
        ret
2:      bstnh a1, 1(a0)                # three: the last two, then the first
        li    t0, 65536
        div   t1, a1, t0
        li    t0, 256
        rem   t1, t1, t0
        st    t1, 0(a0)
        ret
