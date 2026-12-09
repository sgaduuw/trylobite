# The system-call entry Rust makes every call through (#241), shared by
# the servers and, from #241's second step, the programs. A server gets
# its own copy: tools/server.py puts this file ahead of the translation
# and prefixes its labels with the server's (fs$syscall), as every name
# the translation defines. So no label here may be an instruction's name
# (`sys`), which the prefixing would rewrite too.
#
# A call's number and arguments are six whole words at tp, a0 to a5,
# and the call leaves a0 to a5 there: Rust stores and loads each with
# detrytus' word builtins (crates/trysys), so no word is cut to 32 bits
# on the way. tp points at the calling thread's own six words, which its
# start code sets before the first call.

        .compress

# syscall(): the call the words at tp name. One a caught signal cut
# short (E_INTR) had not happened, so it is made again from the words,
# which still hold its arguments only because no handler calls through
# this thread's words: a signal entry that calls gives its handler six
# words of its own. A descriptor call (SYS_IOCALL) comes back with its
# registers made a SYS_CALL's, so the registers will not do. Clobbers
# a0 to a5 and t0.
syscall:
1:      lw    a0, 0(tp)
        lw    a1, 3(tp)
        lw    a2, 6(tp)
        lw    a3, 9(tp)
        lw    a4, 12(tp)
        lw    a5, 15(tp)
        sys
        li    t0, E_INTR
        beq   a0, t0, 1b
        sw    a0, 0(tp)
        sw    a1, 3(tp)
        sw    a2, 6(tp)
        sw    a3, 9(tp)
        sw    a4, 12(tp)
        sw    a5, 15(tp)
        ret

# rt_words(): tp, the address of this thread's six words.
rt_words:
        mv    a0, tp
        ret

# abort(): what a panic does, and LLVM's abort.
abort:  li    a1, RUST_PANIC
        li    a0, SYS_EXIT
        sys

        .nocompress
