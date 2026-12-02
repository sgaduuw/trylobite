# The file server's sum, alone in a file so that a test can assemble it
# without the server (tests/test_fs_sum.py): user/fsd.s includes it.

# fs_sum(p, n, skip, out): the sum (lib/rust/tryfs/src/sum.rs) of any
# block over the n words from p, word skip counted as 0 (where the
# block keeps the sum: N_SUM in a node, SB_SUM in the superblock), as a
# word at out. s = 2s + w wraps in a register just as sum.rs keeps it
# within a word, so this is the same sum in a few steps a word instead
# of 64-bit arithmetic's hundreds.
fs_sum:
        li    t0, 0                    # t0: the sum
        li    t1, 0                    # t1: the word's index
        mv    t3, a2                   # t3: the word counted as 0
        beqz  a1, 3f
1:      lw    t2, 0(a0)
        bne   t1, t3, 2f
        li    t2, 0
2:      add   t0, t0, t0
        add   t0, t0, t2
        addi  a0, a0, 3
        addi  t1, t1, 1
        blt   t1, a1, 1b
3:      sw    t0, 0(a3)
        ret
