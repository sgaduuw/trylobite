"""The lookup a CALL_ line of tests/kernel.py expands to: one that fails is
not a pid, and one a caught signal cut short is made again."""

from tests.kernel import EXIT, LOOKUP_FAILED, _call_lookup, find_servers, run, wait_for
from tests.test_ipc import QPINFO, signal, spawn, until_state


def test_a_call_whose_lookup_fails_does_not_call_a_bogus_pid():
    # An empty name: lookup gives E_INVAL (-10). The expansion must exit
    # LOOKUP_FAILED, not fall through with a1 = -10 and call that.
    init = f"""
{_call_lookup("", "empty", "look")}
        li    a0, SYS_EXIT
        li    a1, 0
        sys
empty:  .string ""
"""
    assert run(init).code_of(0) == LOOKUP_FAILED


CHILD = f"""
        .gp   USER_GP
        li    a0, SYS_SIGACTION
        li    a1, SIGUSR1
        li    a2, SIG_CATCH
        la    a3, c_h
        sys
        CALL_FS
        mv    t2, a1                   # the pid the lookup found
        lw    t0, c_hits
        li    t1, 100
        mul   a1, t0, t1
        add   a1, a1, t2
        addi  a1, a1, 1
        {EXIT}
c_h:    lw    t0, c_hits
        addi  t0, t0, 1
        sw    t0, c_hits
        li    a0, SYS_SIGRETURN
        sys
        .align 1
c_hits: .word 0
"""


def test_call_looks_again_when_a_caught_signal_cuts_the_lookup_short():
    # The child sleeps in its lookup; a caught SIGUSR1 gives it E_INTR, and
    # init then registers "fs". CALL_FS must look again and find process 0.
    # Exit code: handler hits * 100 + pid + 1 = 101.
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {until_state("s1", "ST_LOOKUP")}
        {signal("SIGUSR1", "s1")}
        li    a0, SYS_REGISTER
        la    a1, fsname
        li    a2, 1
        sys
        {wait_for("s1")}
        {EXIT}
fsname: .string "fs"
{QPINFO}
"""
    assert run(init, CHILD).code_of(0) == 101


def test_a_call_line_may_end_in_a_comment_and_a_program_may_have_several():
    out = find_servers("a: CALL_FS  # first\n  sys\n  CALL_FS\n", 0)
    assert "CALL_FS" not in out
    assert "find_fs_0_0:" in out and "find_fs_0_1:" in out
