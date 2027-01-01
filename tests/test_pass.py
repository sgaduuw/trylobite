"""pass: a server hands a call it holds on to another server, which
answers it as if the caller had called it (#297, docs/kernel.md,
Messages for servers)."""

import pytest

from tests.kernel import EXIT, build, kernel_with, run, run_image, thread, wait_for
from tests.test_files import PUTN, L, said
from tests.test_ipc import (
    ANSWER,
    NEXT_CALLER,
    SERVER_DATA,
    TELL_INIT,
    call,
    printed,
    signal,
    spawn,
)

E_NOPROC, E_SELF, E_INVAL = -2, -3, -10  # include/layout.s
PASSED = L["PASSED"]

# Passes each call on: to the server w2 names, with w3 and w4 as the
# passed words, having reserved a descriptor for the caller first when
# w1 is 1. A pass that fails is answered with its error.
FRONT = """
        .gp   USER_GP
1:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, 1b
        mv    s1, a0
        mv    s2, a2
        mv    s3, a3
        mv    s4, a4
        beqz  a1, 2f
        li    a0, SYS_RESERVE
        mv    a1, s1
        sys
2:      li    a0, SYS_PASS
        mv    a1, s1
        mv    a2, s2
        mv    a3, s3
        mv    a4, s4
        sys
        beqz  a0, 1b
        mv    a2, a0
        li    a0, SYS_REPLY
        mv    a1, s1
        li    a3, 0
        li    a4, 0
        li    a5, 0
        sys
        j     1b
"""

# Answers each call with the four words it got. With 7 as its third
# word it first gives the caller its handle 0, and answers the
# descriptor in place of the fourth; with 9 it ends, holding the call.
BACK = f"""
        .gp   USER_GP
1:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, 1b
        mv    s1, a0
        mv    s2, a1
        mv    s3, a2
        mv    s4, a3
        mv    s5, a4
        li    t0, 9
        bne   s4, t0, 2f
        li    a1, 0
        {EXIT}
2:      li    t0, 7
        bne   s4, t0, 3f
        li    a0, SYS_GIVE
        mv    a1, s1
        li    a2, 0
        sys
        mv    s5, a0
3:      li    a0, SYS_REPLY
        mv    a1, s1
        mv    a2, s2
        mv    a3, s3
        mv    a4, s4
        mv    a5, s5
        sys
        j     1b
"""


def test_a_passed_call_is_answered_by_the_server_it_was_passed_to():
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {spawn(2, "s2")}
        li    a0, SYS_GETPID
        sys
        mv    s3, a0
        {printed("s1")}
        {call("s1", 0, "s2", 5, 6)}
        {printed("a0", "a1", "a2", "a3")}
        {call("s2", PASSED, "s1", 5, 6)}
        {printed("a0")}
        {call("s1", 0, "s1", 5, 6)}
        {printed("a0")}
        {call("s1", 0, 9, 5, 6)}
        {printed("a0")}
        {call("s1", 0, "s3", 5, 6)}
        {printed("a0")}
        {call("s1", 0, "s2", 7, 0)}
        mv    s4, a3
        {printed("a0", "a3")}
        li    a0, SYS_CLOSE
        mv    a1, s4
        sys
        {printed("a0")}
        {call("s1", 1, "s2", 7, 0)}
        {printed("a0", "a3")}
        {call("s1", 0, "s2", 9, 0)}
        {printed("a0")}
        li    a1, 0
        {EXIT}
{PUTN}
"""
    result = run(init, FRONT, BACK)
    front, *got = said(result)
    # The back server got the call with PASSED, the front's number and
    # the passed words, and its reply reached the caller.
    assert got[:4] == [PASSED, front, 5, 6], got
    # PASSED from a plain call is refused: only pass gives it.
    assert got[4] == E_INVAL, got
    # Passing to itself, to nobody, or to the caller fails, and the
    # front still holds the call to answer.
    assert got[5:8] == [E_SELF, E_NOPROC, E_SELF], got
    # The back server gave the caller a descriptor, which names its handle.
    fd = got[9]
    assert got[8] == PASSED and fd >= 0, got
    assert got[10] == 0, got
    # What the front reserved and did not fill is free again once it
    # passes the call: the back server's give takes that descriptor.
    assert got[11:13] == [PASSED, fd], got
    # A server that ends holding a passed call fails it.
    assert got[13] == E_NOPROC, got
    assert len(got) == 14, got


def test_a_call_passed_with_a_caught_signal_waiting_is_cut_short():
    """A caller with a caught signal waiting when its call is passed: the
    call is queued again, at a server that has done nothing of it yet, so
    it ends E_INTR at once, as a call made just then would, and the
    handler runs. Without that the back server would answer it, the
    signal waiting behind a call nothing would cut short."""
    client = f"""
        .gp   USER_GP
        li    a0, SYS_SIGACTION
        li    a1, SIGUSR1
        li    a2, SIG_CATCH
        la    a3, handler
        sys
        li    s1, 0
        {call("s1", 0, 0, 5, 6)}
        mv    a1, a0
        {EXIT}
handler:
        li    a0, SYS_SIGRETURN
        sys
"""
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {spawn(2, "s2")}
1:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, 1b
        mv    s3, a0
        li    a0, SYS_KILL
        mv    a1, s1
        li    a2, FOR_SELF
        li    a3, SIGUSR1
        sys
        {printed("a0")}
        li    a0, SYS_PASS
        mv    a1, s3
        mv    a2, s2
        li    a3, 5
        li    a4, 6
        sys
        {printed("a0")}
        li    a0, SYS_WAIT
        mv    a1, s1
        sys
        {printed("a1")}
        {call("s2", 1, 2, 3, 4)}
        {printed("a0")}
        li    a1, 0
        {EXIT}
{PUTN}
"""
    result = run(init, client, BACK)
    assert said(result) == [L["KILL_CAUGHT"], 0, L["E_INTR"], 1], result.console


# A server whose first thread takes every call and hands each on to a
# thread of its own (#234's route for a threaded server, #342). By the
# call's first word: 1 passes it to a new thread, which copies in
# three trytes at the caller's second word and replies with its passer's
# number, the word it was passed and the first tryte it copied; 3 passes
# it to a thread that gives the caller its handle 0 and replies; 2 has a
# new thread reply to a call it was not passed, and answers with that
# reply's result. A descriptor call (IO_ operations are negative) is
# answered 77. Each thread ends alone, and
# the first thread joins it before it receives again.
THREADED = """
        .gp   USER_GP
1:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, 1b
        mv    s1, a0                   # s1: the caller
        mv    s2, a1                   # s2: the first word
        sw    a2, saved
        bltz  s2, 7f
        li    t0, 2
        beq   s2, t0, 3f
        li    a0, SYS_THREAD
        la    a1, t_pass
        li    a2, V_USER - 3000
        li    a3, 0
        li    a4, 0
        sys
        mv    s3, a0                   # s3: the thread
        li    a0, SYS_PASS
        mv    a1, s1
        mv    a2, s3
        mv    a3, s2
        li    a4, 0
        sys
        j     4f
3:      li    a0, SYS_THREAD
        la    a1, t_stray
        li    a2, V_USER - 3000
        mv    a3, s1
        li    a4, 0
        sys
        mv    s3, a0
4:      li    a0, SYS_JOIN
        mv    a1, s3
        li    a2, JOIN_WAIT
        sys
        li    t0, 2
        bne   s2, t0, 1b
        lw    a2, result
        j     8f
7:      li    a2, 77
8:      li    a0, SYS_REPLY
        mv    a1, s1
        li    a3, 0
        li    a4, 0
        li    a5, 0
        sys
        j     1b
t_pass:
1:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, 1b
        mv    s1, a0                   # s1: the caller
        mv    s2, a2                   # s2: who passed it
        mv    s3, a3                   # s3: the word it passed
        li    t0, 3
        beq   s3, t0, 2f
        li    a0, SYS_COPYIN
        mv    a1, s1
        lw    a2, saved
        la    a3, here
        li    a4, 3
        sys
        mv    s5, a0                   # s5: copyin's result
        la    t1, here
        lt    s4, 0(t1)
        j     3f
2:      li    a0, SYS_GIVE
        mv    a1, s1
        li    a2, 0
        sys
        mv    s4, a0                   # s4: the descriptor
        li    s5, 0
3:      li    a0, SYS_REPLY
        mv    a1, s1
        mv    a2, s2
        mv    a3, s3
        mv    a4, s4
        mv    a5, s5
        sys
        li    a0, SYS_TEXIT
        li    a1, 0
        sys
t_stray:
        mv    a1, a0                   # the call this thread was not passed
        li    a0, SYS_REPLY
        li    a2, 0
        li    a3, 0
        li    a4, 0
        li    a5, 0
        sys
        sw    a0, result
        li    a0, SYS_TEXIT
        li    a1, 0
        sys
saved:  .word 0
result: .word 0
here:   .zero 4
"""

THREADED_INIT = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {printed("s1")}
{{body}}
        li    a1, 0
        {EXIT}
{PUTN}
text:   .string "abc"
buf:    .zero 4
"""


def run_threaded(body: str):
    return run(THREADED_INIT.format(body=body), THREADED)


def test_a_server_thread_gets_a_passed_call_and_copies_from_its_caller():
    result = run_threaded(f"""
        {call("s1", 1, "text")}
        {printed("a0", "a1", "a2", "a3")}""")
    server, *got = said(result)
    # The thread was passed the call by the first thread (the server's
    # number), as 1 (the word it passed), and read "abc" from the caller
    # (its first tryte is "a").
    assert got == [server, 1, ord("a"), 0], got


def test_a_server_thread_cannot_reply_to_a_call_another_holds():
    result = run_threaded(f"""
        {call("s1", 2, 0)}
        {printed("a0")}""")
    assert said(result)[1:] == [E_NOPROC], result.console


def test_a_handle_a_server_thread_gave_outlives_the_thread():
    result = run_threaded(f"""
        {call("s1", 3, 0)}
        mv    s4, a2
        {printed("a2")}
        li    a0, SYS_READ
        mv    a1, s4
        la    a2, buf
        li    a3, 1
        sys
        {printed("a0")}
""")
    _, fd, first = said(result)
    # The read arrives at the first thread, which answers 77. It takes
    # the read only after it has joined the thread that gave the handle,
    # so that thread has ended by then.
    assert (fd, first) == (0, 77), result.console


def test_a_call_a_thread_passes_names_its_process():
    # The front's second thread receives and passes: the back is told the
    # front's process, whose memory and handles they are, not the thread.
    front = f"""
        .gp   USER_GP
        li    a0, SYS_THREAD
        la    a1, tp_serve
        li    a2, V_USER - 3000
        sys
        mv    s1, a0
        li    a0, SYS_SEND              # init: the thread to call
        li    a1, 0
        mv    a2, s1
        sys
        li    a0, SYS_JOIN
        mv    a1, s1
        li    a2, JOIN_WAIT
        sys
        li    a1, 0
        {EXIT}
tp_serve:
1:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, 1b
        mv    a1, a0                    # to the server a2 names, with the
        mv    t1, a3                    # call's last two words swapped
        mv    a3, a4
        mv    a4, t1
        li    a0, SYS_PASS
        sys
        li    a0, SYS_TEXIT
        li    a1, 0
        sys
"""
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {spawn(2, "s2")}
        li    a0, SYS_RECV
        sys
        mv    s3, a1
        {call("s3", 0, "s2", 5, 6)}
        {printed("a0", "a1", "a2", "a3")}
        sub   a0, s3, s1
        call  putn
        li    a1, 0
        {EXIT}
{PUTN}
"""
    result = run(init, front, BACK)
    *words, thread = said(result)
    assert words == [PASSED, 1, 6, 5], result.console
    assert thread != 0, "the front's first thread served"


# kernel/data.s: how long pass waits, in ticks, between the D for the
# caller's reservations and the locks the call moves under.
PASS_HOLD = "pass_hold: .word 0"
PASS_HELD = 4_000_000  # ticks

# The caller of the test below, process 1: a thread that tells init its
# number, then the clock and ends the process, when init says, and its first
# thread, which calls init.
ENDING_CALLER = f"""
        .gp   USER_GP
        {thread("ender")}
        {TELL_INIT}
        li    a0, SYS_CALL
        li    a1, 0
        li    a2, 0
        sys
1:      j     1b
ender:  li    a0, SYS_RECV
        sys
        csrr  a0, time
        {TELL_INIT}
        li    a1, 7
        {EXIT}
"""

# The server passed to, process 2: it takes calls and answers none.
TAKER = """
        .gp   USER_GP
1:      li    a0, SYS_RECEIVE
        sys
        j     1b
"""


@pytest.mark.parametrize("harts", [2, 3])
def test_a_call_whose_caller_ends_as_it_is_passed_is_not_passed(harts):
    # pass (C4c1) takes the D of the caller's process for its reservations,
    # then the caller's lock. The caller's process ends in between
    # (pass_hold): the pass finds no call to pass, E_NOPROC, and the
    # reservation goes with the process, whose burial waits for the D. init
    # prints the caller, the reservation, the pass, the clock before it,
    # when the process ended and the clock after, the reply's result and how
    # the caller ended.
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        li    a0, SYS_RECV             # the ender
        sys
        mv    s5, a1
        {spawn(2, "s2")}
        {NEXT_CALLER}
        li    a0, SYS_RESERVE
        mv    a1, s6
        sys
        call  putn
        li    a0, SYS_SEND             # the caller's process ends
        mv    a1, s5
        li    a2, 1
        sys
        csrr  s7, time
        li    a0, SYS_PASS
        mv    a1, s6
        mv    a2, s2
        li    a3, 0
        li    a4, 0
        sys
        csrr  s8, time
        call  putn
        mv    a0, s7
        call  putn
        li    a0, SYS_RECV
        sys
        mv    a0, a1
        call  putn
        mv    a0, s8
        call  putn
        {ANSWER}
        call  putn
        {wait_for("s1")}
        call  putn
        {signal("SIGKILL", "s2")}
        {wait_for("s2")}
        li    a1, 0
        {EXIT}
{SERVER_DATA}
"""
    kernel = kernel_with("data.s", PASS_HOLD, f"pass_hold: .word {PASS_HELD}")
    image = build(init, ENDING_CALLER, TAKER, kernel=str(kernel))
    result = run_image(image, harts=harts, max_steps=400_000_000)
    assert result.exit_code == 0, result.console[-400:]
    k = image.symbols
    _, fd, passed, before, ended, after, replied, how = said(result)
    assert before < ended < before + PASS_HELD // 2 < after, result.console  # in it
    assert fd >= 0 and passed == replied == E_NOPROC, result.console
    assert how == k["WAIT_EXITED"], result.console
