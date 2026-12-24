# tst_end_input(sig): catch signal sig with a handler that closes standard
# input (include/layout.s, Signals): 0 or more, or a negative error. A read
# the signal cut short is made again (lib/tryst-sys.s), and that one and
# every later one fail, so whenever the signal comes, the program finds its
# input at an end. A flag would be missed between a look at it and the
# read. sigreturn puts back every register, so the handler may use any.
# tools/fs.py adds this to a Tryst program that calls it.

        .compress
tst_end_input:
        mv    a1, a0
        li    a2, SIG_CATCH
        la    a3, 1f
        li    a0, SYS_SIGACTION
        sys
        ret
1:      mv    t0, a1                   # the frame: the kernel keeps t0
        li    a1, STDIN
        li    a0, SYS_CLOSE
        sys
        mv    a1, t0
        li    a0, SYS_SIGRETURN
        sys
        .nocompress
