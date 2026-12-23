# tst_catch(sig): catch signal sig with a handler that does nothing
# (include/layout.s, Signals): 0 or more, or a negative error. A program
# that catches a signal is not ended or stopped by it, and unlike one it
# ignores, its children do not inherit that. The kernel starts the entry
# with a1 = the frame, which is what sigreturn takes, so it needs neither
# stack nor registers. tools/fs.py adds this to a Tryst program that
# catches one.

        .compress
tst_catch:
        mv    a1, a0
        li    a2, SIG_CATCH
        la    a3, 1f
        li    a0, SYS_SIGACTION
        sys
        ret
1:      li    a0, SYS_SIGRETURN
        sys
        .nocompress
