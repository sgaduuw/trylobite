# The IP server's checksum, alone in a file so that a test can assemble
# it without the server (tests/test_ipd_sum.py): servers/ipd/ipd.s includes it.

# ip_sum: a0 = the Internet checksum of the a1 octets at a0, starting
# from the sum a2 (0, or ip_pseudo's): the ones' complement of their
# ones'-complement sum, as 16-bit words, an odd last octet padded with 0.
# Over a header or message holding its own checksum it is 0 when that is
# right. Clobbers a1, a2, t0 and t1.
#
# bsum (detrytus isa.md 7.14) adds the octets into a2 a pair at a time,
# big-endian, with the end-around carry, and leaves it folded to 16 bits.
# With no octets it leaves a2 as it came, which may be past 16 bits, so
# the fold after it is still needed then.
ip_sum:
        bsum  a2, a0, a1
        li    t1, 65536                # fold the carries back in
1:      blt   a2, t1, 2f
        div   t0, a2, t1
        rem   a2, a2, t1
        add   a2, a2, t0
        j     1b
2:      li    a0, 65535
        sub   a0, a0, a2
        ret
