# tryst_write(stream, p, n): write the n trytes at p to standard output
# (1) or standard error (2), as Tryst's print forms do (detrytus
# docs/abi.md, section 3): in as many writes as it takes, one a caught
# signal cut short (E_INTR) made again. The forms have nowhere to give an
# error, so the rest is dropped at one, and at a write that takes
# nothing. tools/fs.py adds this to a Tryst program that prints with them.

        .compress
tryst_write:
        mv    t0, a0                    # the kernel keeps t0 to t3
        mv    t1, a1
        mv    t2, a2
        li    t3, E_INTR
1:      beqz  t2, 2f
        li    a0, SYS_WRITE
        mv    a1, t0
        mv    a2, t1
        mv    a3, t2
        sys
        beq   a0, t3, 1b
        blez  a0, 2f
        add   t1, t1, a0
        sub   t2, t2, a0
        j     1b
2:      ret
        .nocompress
