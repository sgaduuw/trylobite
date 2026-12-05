# The IP server's runtime for its Rust (user/rust/ipd): the memcpy,
# memmove, memset, memcmp and bcmp that LLVM calls without the program
# asking, which tools/server.py prefixes with ip$. They are the file
# server's (user/fs_copy.s, and user/fsd.s's memset, memcmp and bcmp),
# relabelled: sharing one copy between the two is left for later, and
# tests/test_ip_rt.py fails if their instructions part. user/ipd-rs.s
# includes them.

# memcpy(dst, src, n) and memmove(dst, src, n): dst. The Rust copies its
# own structs with them (the server's records, a header or reply it
# builds), and any frame or buffer it moves other than through
# ip_tcopy, at whatever alignment its layout of 8 trytes to a unit
# gives, so they go a word (3 trytes) at a time however dst and src sit
# on words. A word at A is A - 1 to A + 1, A a multiple of 3, its first
# tryte the lowest (detrytus docs/isa.md 5.2).
#
# Trytes go one at a time until dst is at a word's first tryte, then a
# dst word at a time while one fits, then the last few one at a time.
# Where src sits alike, each dst word is a src word. Where it does not,
# the dst word's trytes are in two src words, lo below and hi above:
# lo shifted right by 9 or 18 trits brings its one or two trytes down,
# hi shifted left by 18 or 9 brings the rest up, and since the two share
# no trit their sum is the word. Two dst words a turn, so that the word
# read as one's hi is the next one's lo without a move.
#
# memmove with dst above src does the same from the end down. Either
# way each src tryte is read before any store reaches it, as in a copy
# through a temporary: stores trail the reads in the direction of the
# copy, and a word held over was read before the stores since.
#
# Stores are whole dst words inside [dst, dst + n), the rest trytes.
# Every src word read holds a tryte the dst word being built needs, so a
# read passes either end of the source by at most two trytes, within a
# word that holds one of its trytes, and so never touches a page the
# source does not (a word never straddles a page). Remainders are
# remr's, -1, 0 or +1 whatever the sign of the address: rem's would take
# a negative address's sign, and the kernel's addresses are negative.
ip$memmove:
        blt   a1, a0, 20f              # dst above src: from the end down
ip$memcpy:
        mv    t0, a0                   # t0: the next dst tryte
        add   t2, a0, a2               # t2: dst's end
        li    a3, 3
1:      bge   t0, t2, 9f               # trytes until t0 + 1 is a word
        addi  t1, t0, 1
        remr  t1, t1, a3
        beqz  t1, 2f
        lt    t1, 0(a1)
        st    t1, 0(t0)
        addi  a1, a1, 1
        addi  t0, t0, 1
        j     1b
2:      addi  a4, t2, -3               # words while t0 <= a4
        blt   a4, t0, 8f
        remr  t6, a1, a3               # t6: -1 with src at a word's first
        addi  t1, t6, 1                # tryte, as dst is, 0 at a centre,
        beqz  t1, 7f                   # +1 at a last tryte
        sub   a1, a1, t6               # a1: lo, the word src's tryte is in
        li    t1, -9
        mul   t5, t1, t6
        addi  a5, t5, -9               # a5: lo's shift, -9 or -18
        addi  a3, t5, 18               # a3: hi's, 18 or 9
        addi  a2, t2, -6               # two words while t0 <= a2
        lw    t3, 0(a1)
        blt   a2, t0, 4f
3:      lw    t4, 3(a1)                # hi, and the next word's lo
        sh    t1, t3, a5
        sh    t3, t4, a3
        add   t1, t1, t3
        sw    t1, 1(t0)
        lw    t3, 6(a1)                # its hi, and the lo after
        sh    t1, t4, a5
        sh    t4, t3, a3
        add   t1, t1, t4
        sw    t1, 4(t0)
        addi  a1, a1, 6
        addi  t0, t0, 6
        bge   a2, t0, 3b
4:      blt   a4, t0, 5f               # a last word on its own
        lw    t4, 3(a1)
        sh    t1, t3, a5
        sh    t4, t4, a3
        add   t1, t1, t4
        sw    t1, 1(t0)
        addi  a1, a1, 3
        addi  t0, t0, 3
5:      add   a1, a1, t6               # src's tryte for t0 again
        j     8f
7:      lw    t1, 1(a1)                # alike: word for word
        sw    t1, 1(t0)
        addi  a1, a1, 3
        addi  t0, t0, 3
        bge   a4, t0, 7b
8:      bge   t0, t2, 9f               # the last few, a tryte at a time
        lt    t1, 0(a1)
        st    t1, 0(t0)
        addi  a1, a1, 1
        addi  t0, t0, 1
        j     8b
9:      ret
20:     add   t0, a0, a2               # t0: just past the next dst tryte
        add   a1, a1, a2               # a1: just past the next src tryte
        li    a3, 3
21:     bge   a0, t0, 9b               # trytes until t0 + 1 is a word
        addi  t1, t0, 1
        remr  t1, t1, a3
        beqz  t1, 22f
        addi  t0, t0, -1
        addi  a1, a1, -1
        lt    t1, 0(a1)
        st    t1, 0(t0)
        j     21b
22:     addi  a4, a0, 3                # words while t0 >= a4
        blt   t0, a4, 28f
        remr  t6, a1, a3               # t6 as forward, for the src tryte
        addi  t1, t6, 1                # of the dst word's first below t0:
        beqz  t1, 27f                  # 3 below a1, the same remainder
        sub   a1, a1, t6               # a1: hi, the word src's last is in
        li    t1, -9
        mul   t5, t1, t6
        addi  a5, t5, -9               # a5: lo's shift, -9 or -18
        addi  a3, t5, 18               # a3: hi's, 18 or 9
        addi  a2, a0, 6                # two words while t0 >= a2
        lw    t3, 0(a1)
        blt   t0, a2, 24f
23:     lw    t4, -3(a1)               # lo, and the next word's hi
        sh    t1, t4, a5
        sh    t3, t3, a3
        add   t1, t1, t3
        sw    t1, -2(t0)
        lw    t3, -6(a1)               # its lo, and the hi after
        sh    t1, t3, a5
        sh    t4, t4, a3
        add   t1, t1, t4
        sw    t1, -5(t0)
        addi  a1, a1, -6
        addi  t0, t0, -6
        bge   t0, a2, 23b
24:     blt   t0, a4, 25f              # a last word on its own
        lw    t4, -3(a1)
        sh    t1, t4, a5
        sh    t3, t3, a3
        add   t1, t1, t3
        sw    t1, -2(t0)
        addi  a1, a1, -3
        addi  t0, t0, -3
25:     add   a1, a1, t6               # just past src's tryte for t0 again
        j     28f
27:     lw    t1, -2(a1)               # alike: word for word
        sw    t1, -2(t0)
        addi  a1, a1, -3
        addi  t0, t0, -3
        bge   t0, a4, 27b
28:     bge   a0, t0, 9b               # the first few, a tryte at a time
        addi  t0, t0, -1
        addi  a1, a1, -1
        lt    t1, 0(a1)
        st    t1, 0(t0)
        j     28b

# memset(dst, byte, n): dst. A word of three such trytes at a time.
ip$memset:
        mv    t0, a0
        add   t2, a0, a2
        li    a3, 3
1:      bge   t0, t2, 4f               # trytes until t0 + 1 is a word
        addi  t1, t0, 1
        rem   t1, t1, a3
        beqz  t1, 2f
        st    a1, 0(t0)
        addi  t0, t0, 1
        j     1b
2:      li    t1, 19683                # the word: byte in each tryte
        mul   a4, a1, t1
        add   a4, a4, a1
        mul   a4, a4, t1
        add   a4, a4, a1
        addi  a5, t2, -9
3:      blt   a5, t0, 5f               # nine trytes a turn
        sw    a4, 1(t0)
        sw    a4, 4(t0)
        sw    a4, 7(t0)
        addi  t0, t0, 9
        j     3b
5:      bge   t0, t2, 4f
        st    a1, 0(t0)
        addi  t0, t0, 1
        j     5b
4:      ret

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
