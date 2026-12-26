# tst_notice(sig, flag): catch signal sig with a handler that sets the word
# at flag to 1 and the alarm of the thread it runs in for now
# (include/layout.s, Signals and SYS_ALARM): 0 or more, or a negative error.
# A server sleeps in receive, which goes again after a signal
# (lib/tryst-receive.s): the alarm's notice is what it comes back with, also
# if the signal comes between a look at the flag and the receive. sigreturn
# puts back every register, so the handler may use any. tools/fs.py adds this
# to a Tryst program that calls it (tryst/trystd/signal.tst).

        .compress
tst_notice:
        la    t0, tst$flag
        sw    a1, 0(t0)
        mv    a1, a0
        li    a2, SIG_CATCH
        la    a3, 1f
        li    a0, SYS_SIGACTION
        sys
        ret
1:      mv    t0, a1                   # the frame: the kernel keeps t0
        la    t1, tst$flag
        lw    t1, 0(t1)
        li    t2, 1
        sw    t2, 0(t1)
        li    a1, 0                    # a time that has been: now
        li    a2, 0
        li    a3, ALARM_NOTICE
        li    a0, SYS_ALARM
        sys
        mv    a1, t0
        li    a0, SYS_SIGRETURN
        sys
        .nocompress

        .align 1
tst$flag: .word 0
