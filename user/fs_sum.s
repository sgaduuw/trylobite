# The file server's sum, alone in a file so that a test can assemble it
# without the server (tests/test_fs_sum.py): user/fsd.s includes it.

# fs_sum(p, n, skip, out): the sum (lib/rust/tryfs/src/sum.rs) of any
# block over the n words from p, word skip counted as 0 (where the
# block keeps the sum: N_SUM in a node, SB_SUM in the superblock), as a
# word at out. s = 2s + w wraps in a register just as sum.rs keeps it
# within a word, so this is the same sum in a few steps a word instead
# of 64-bit arithmetic's hundreds. Two loops, one each side of word skip,
# so that a word costs 5 steps, not 7 with an index to compare: a data
# block is 6,561 words, summed at every write. skip is never negative
# (the Rust passes a usize); n or more means no word is skipped.
fs_sum:
        li    t0, 0                    # t0: the sum
        li    t1, 3
        mul   t2, a1, t1
        add   t4, a0, t2               # t4: just past the last word
        mul   t2, a2, t1
        add   t3, a0, t2               # t3: the word counted as 0
        blt   t3, t4, 1f
        mv    t3, t4                   # past the end: every word counts
1:      bge   a0, t3, 3f
2:      lw    t2, 0(a0)
        add   t0, t0, t0
        add   t0, t0, t2
        addi  a0, a0, 3
        blt   a0, t3, 2b
3:      bge   a0, t4, 5f               # the word counted as 0
        add   t0, t0, t0
        addi  a0, a0, 3
        bge   a0, t4, 5f
4:      lw    t2, 0(a0)
        add   t0, t0, t0
        add   t0, t0, t2
        addi  a0, a0, 3
        blt   a0, t4, 4b
5:      sw    t0, 0(a3)
        ret
