"""pass: a server hands a call it holds on to another server, which
answers it as if the caller had called it (#297, docs/kernel.md,
Messages for servers)."""

from tests.kernel import EXIT, run
from tests.test_files import PUTN, L, said
from tests.test_ipc import call, printed, spawn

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
