# The network server's trytes copies, alone in a file so that a test can
# assemble them without the server (tests/test_ipd_copy.py): user/ipd.s
# includes them.

# ip_tshift: drop the first a2 of the a1 trytes buffer a0 holds, moving
# the rest to its start. ip_tcopy: copy a2 trytes from a0 to a1, first
# to last, so a1 may be below a0 where they overlap. Clobber a0..a2,
# t0..t2.
ip_tshift:
        sub   t0, a1, a2
        mv    a1, a0
        add   a0, a0, a2
        mv    a2, t0
ip_tcopy:
        # Octets, so bld and bst move four at a time from any address (a
        # tryte that is not an octet would not survive bst's mod 2^32):
        # sixteen a lap, then four, then one. Each pair of loads comes
        # before its stores, which is right for a1 below a0.
        li    t2, 16
1:      blt   a2, t2, 2f
        bld   t0, 0(a0)
        bld   t1, 4(a0)
        bst   t0, 0(a1)
        bst   t1, 4(a1)
        bld   t0, 8(a0)
        bld   t1, 12(a0)
        bst   t0, 8(a1)
        bst   t1, 12(a1)
        addi  a0, a0, 16
        addi  a1, a1, 16
        addi  a2, a2, -16
        j     1b
2:      li    t2, 4
3:      blt   a2, t2, 4f
        bld   t0, 0(a0)
        bst   t0, 0(a1)
        addi  a0, a0, 4
        addi  a1, a1, 4
        addi  a2, a2, -4
        j     3b
4:      blez  a2, 5f
        lt    t0, 0(a0)
        st    t0, 0(a1)
        addi  a0, a0, 1
        addi  a1, a1, 1
        addi  a2, a2, -1
        j     4b
5:      ret
