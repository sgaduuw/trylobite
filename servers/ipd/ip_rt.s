# The IP server's runtime for its Rust (servers/ipd): the memcpy,
# memmove, memset, memcmp and bcmp that LLVM calls without the program
# asking, which tools/server.py prefixes with ip$. They are the file
# server's (servers/fsd/fs_copy.s, and servers/fsd/fsd.s's memset, memcmp and bcmp),
# relabelled: sharing one copy between the two is left for later, and
# tests/test_ip_rt.py fails if their instructions part. servers/ipd/ipd.s
# includes them.

# memcpy(dst, src, n) and memmove(dst, src, n): dst. The Rust copies its
# own structs with them (the server's records, a header or reply it
# builds), and any frame or buffer it moves other than through
# ip_tcopy. tmove (detrytus isa.md 7.14) copies the n trytes as through
# a temporary, whatever the overlap and wherever dst and src sit on
# words, and reads only the source's trytes. It moves its registers, so
# it works on a copy of dst and a0 comes back as it came. Clobbers t0,
# a1 and a2.
ip$memmove:
ip$memcpy:
        mv    t0, a0
        tmove t0, a1, a2
        ret

# memset(dst, byte, n): dst, by tfill, which stores the tryte n times
# (detrytus isa.md 7.14). Clobbers t0 and a2.
ip$memset:
        mv    t0, a0
        tfill t0, a1, a2
        ret

# memcmp(a, b, n) and bcmp(a, b, n): below, at or above 0 as the first
# tryte that differs is lower, the same or higher in a, as an i32.
ip$bcmp:
ip$memcmp:
        add   t2, a0, a2
1:      bge   a0, t2, 2f
        lt    t0, 0(a0)
        lt    t1, 0(a1)
        bne   t0, t1, 3f
        addi  a0, a0, 1
        addi  a1, a1, 1
        j     1b
2:      li    a0, 0
        ret
3:      sub   a0, t0, t1
        li    t0, IP_I32_MASK
        band  a0, a0, t0
        ret
