# The network server's checksum, alone in a file so that a test can
# assemble it without the server (tests/test_ipd_sum.py): user/ipd.s
# includes it.

# ip_sum: a0 = the Internet checksum of the a1 octets at a0, starting
# from the sum a2 (0, or ip_pseudo's): the ones' complement of their
# ones'-complement sum, as 16-bit words, an odd last octet padded with 0.
# Over a header or message holding its own checksum it is 0 when that is
# right. Clobbers a1, t0, t1, t3.
#
# bld reads four octets at a time, least significant first, at any
# address. Their ones'-complement sum as 32-bit words, folded to 16 bits,
# is the sum of the octets as little-endian 16-bit words (2^16 is 1 in
# it); times 256, folded, it is the big-endian sum, a byte swap. The 0 to
# 3 octets left start at an even offset, so they are added a pair at a
# time big-endian, as before. A frame is up to a page of octets, more
# than a word holds as a plain sum of 32-bit words, so the sum is folded
# at 2^40 (2^32 is also 1).
ip_sum:
        li    t3, 0                    # t3: the sum of 32-bit words
1:      li    t0, 16                   # sixteen octets a lap
        blt   a1, t0, 3f
        bld   t0, 0(a0)
        add   t3, t3, t0
        bld   t0, 4(a0)
        add   t3, t3, t0
        bld   t0, 8(a0)
        add   t3, t3, t0
        bld   t0, 12(a0)
        add   t3, t3, t0
        addi  a0, a0, 16
        addi  a1, a1, -16
        li    t1, 1099511627776        # 2^40
        blt   t3, t1, 1b
        li    t1, 4294967296           # 2^32: fold, then on
        div   t0, t3, t1
        rem   t3, t3, t1
        add   t3, t3, t0
        j     1b
3:      li    t0, 4                    # then four at a time
        blt   a1, t0, 4f
        bld   t0, 0(a0)
        add   t3, t3, t0
        addi  a0, a0, 4
        addi  a1, a1, -4
        j     3b
4:      li    t1, 65536                # fold to 16 bits
5:      blt   t3, t1, 6f
        div   t0, t3, t1
        rem   t3, t3, t1
        add   t3, t3, t0
        j     5b
6:      li    t0, 256                  # little-endian to big
        mul   t3, t3, t0
        add   t3, t3, a2               # and the sum it starts from
7:      li    t0, 2                    # the last 0 to 3 octets
        blt   a1, t0, 8f
        lt    t0, 0(a0)
        li    t1, 256
        mul   t0, t0, t1
        lt    t1, 1(a0)
        add   t0, t0, t1
        add   t3, t3, t0
        addi  a0, a0, 2
        addi  a1, a1, -2
        j     7b
8:      beqz  a1, 9f
        lt    t0, 0(a0)
        li    t1, 256
        mul   t0, t0, t1
        add   t3, t3, t0
9:      li    t1, 65536                # fold the carries back in
10:     blt   t3, t1, 11f
        div   t0, t3, t1
        rem   t3, t3, t1
        add   t3, t3, t0
        j     10b
11:     li    a0, 65535
        sub   a0, a0, t3
        ret
