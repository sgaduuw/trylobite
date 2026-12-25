# tst_thread(arg, stack): start a thread of the calling process, with a0
# = arg, sp = stack and the caller's gp: its number, or E_NOSLOT. It runs
# the program's root `fn thread(arg: Word) -> Word`, prog$thread, as
# tryst-start.s runs prog$run, and ends with what that gives, the code
# join hands back. Tryst has no function pointers (detrytus
# docs/tryst.md), so that one function starts every thread. tools/fs.py
# adds this to a Tryst program that calls tst_thread (tryst/trystd/thread.tst).

        .compress
tst_thread:
        mv    a3, a0
        mv    a2, a1
        la    a1, tst$thread
        li    a4, 0
        li    a0, SYS_THREAD
        sys
        ret

tst$thread:
        call  prog$thread
        mv    a1, a0
        li    a0, SYS_TEXIT
        sys
1:      j     1b                       # it never returns here
