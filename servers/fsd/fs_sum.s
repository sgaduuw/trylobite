# The file server's sum, alone in a file so that a test can assemble it
# without the server (tests/test_fs_sum.py): servers/fsd/fsd.s includes it.

# fs_sum(p, n, skip, out): the sum (crates/tryfs/src/sum.rs) of any
# block over the n words from p, word skip counted as 0 (where the
# block keeps the sum: N_SUM in a node, SB_SUM in the superblock), as a
# word at out. wsum (detrytus isa.md 7.14) is that sum, s = 2s + w
# through wrap as sum.rs keeps it within a word, a page of words a step:
# over the words before skip, then a doubling for skip, then over the
# rest. skip is never negative (the Rust passes a usize); n or more
# means no word is skipped. Clobbers a0, t0 and t1.
fs_sum:
        li    t0, 0                    # t0: the sum
        min   t1, a2, a1               # t1: the words before skip
        wsum  t0, a0, t1               # a0 moves past them
        bge   a2, a1, 1f               # skip at or past the end: done
        add   t0, t0, t0               # word skip, counted as 0
        addi  a0, a0, 3
        sub   t1, a1, a2
        addi  t1, t1, -1               # t1: the words after it
        wsum  t0, a0, t1
1:      sw    t0, 0(a3)
        ret
