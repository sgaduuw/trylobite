# The file server's memcpy and memmove, alone in a file so that a test
# can assemble them without the server (tests/test_fsd_copy.py):
# user/fsd.s includes them.

# memcpy(dst, src, n) and memmove(dst, src, n): dst. Blocks are copied
# with these too, and the Rust copies and clears its keys and items with
# them often, so they go a word (3 trytes) at a time where dst and src
# line up alike (a word at A is A - 1 to A + 1, A a multiple of 3), else
# a tryte at a time.
fs$memmove:
        blt   a1, a0, 8f               # dst above src: copy from the end
fs$memcpy:
        mv    t0, a0
        add   t2, a1, a2               # t2: src's end
        sub   t1, a0, a1
        li    a3, 3
        rem   t1, t1, a3
        bnez  t1, 4f                   # they do not line up: trytes
1:      bge   a1, t2, 7f               # trytes until src + 1 is a word
        addi  t1, a1, 1
        rem   t1, t1, a3
        beqz  t1, 2f
        lt    t1, 0(a1)
        st    t1, 0(t0)
        addi  a1, a1, 1
        addi  t0, t0, 1
        j     1b
2:      addi  a4, t2, -3               # words while 3 trytes are left
3:      blt   a4, a1, 5f
        lw    t1, 1(a1)
        sw    t1, 1(t0)
        addi  a1, a1, 3
        addi  t0, t0, 3
        j     3b
4:
5:      bge   a1, t2, 7f               # the last few, a tryte at a time
        lt    t1, 0(a1)
        st    t1, 0(t0)
        addi  a1, a1, 1
        addi  t0, t0, 1
        j     5b
7:      ret
8:      add   t0, a0, a2               # backwards, a tryte at a time
        add   a1, a1, a2
9:      beq   t0, a0, 7b
        addi  t0, t0, -1
        addi  a1, a1, -1
        lt    t1, 0(a1)
        st    t1, 0(t0)
        j     9b
