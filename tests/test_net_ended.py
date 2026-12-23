"""A read of a process that ended, in the network server: another process
gets its number in time, and must not get its answer. (A send of one is
over long before the kernel has gone through every other number, so what
the server does with that is tested in tryst/netd alone.)"""

from tests.kernel import exit_with, start, wait_for
from tests.test_net import net_call, run


def big(op: str) -> str:
    """Send or receive a page, in the heap. The device takes about 19,800
    rounds to send one."""
    return f"""
        li    a0, SYS_BRK
        li    a1, V_USER + 9842 + PAGE
        sys
        li    s1, V_USER + 9842
        li    s2, FRAME_MAX
        {net_call(op, "s1", "s2")}
        {exit_with("a0")}
"""


def until_held(pid: str) -> str:
    """Yield until process pid's call is held by a server."""
    return f"""
1:      li    a0, SYS_YIELD
        sys
        li    a0, SYS_PROC
        mv    a1, {pid}
        la    a2, info
        sys
        la    t0, info
        lw    t0, PI_STATE(t0)
        li    t1, ST_REPLY
        bne   t0, t1, 1b"""


def tell(pid: str) -> str:
    """Send process pid the message it waits for."""
    return f"""
        li    a0, SYS_SEND
        mv    a1, {pid}
        li    a2, 0
        sys"""


def test_a_read_that_waited_does_not_answer_the_next_process_of_that_number():
    # The one that read is killed, and processes come and go until one has
    # its number. That one sends while another's frame is on its way, which
    # comes back before its own send is done: no answer to a send.
    sender = f"""
        li    a0, SYS_RECV
        sys
        {big("NT_SEND")}
"""
    # Process 3 reads the first time, and sends the second.
    other = f"""
        li    a0, SYS_GETPID
        sys
        li    t0, 3
        bne   a0, t0, 2f
        li    a0, SYS_RECV
        sys
        bnez  a1, 3f
        {big("NT_SEND")}
3:      {big("NT_RECEIVE")}
2:      {exit_with("zero")}
"""
    init = f"""
        {start(1)}
        mv    s6, a0
        {start(2)}
        mv    s5, a0
        li    a0, SYS_SEND
        mv    a1, s5
        li    a2, 1                    # read
        sys
        {until_held("s5")}
        li    a0, SYS_KILL
        mv    a1, s5
        li    a2, FOR_SELF
        li    a3, SIGKILL
        sys
        {wait_for("s5")}
        li    s7, 0                    # s7: the processes started since
4:      {start(2)}
        addi  s7, s7, 1
        beq   a0, s5, 5f
        bltz  a0, 6f
        mv    s4, a0
        {wait_for("s4")}
        j     4b
5:      {tell("s6")}
        {until_held("s6")}
        {tell("s5")}
        {wait_for("s5")}
        mv    a0, a1
6:      {exit_with("a0")}
        .align 1
info:   .words PROCINFO / 3
"""
    result = run(init, sender, other)
    assert result.code_of(3) == 0, result.console
    assert result.code_of(0) == 0, result.console
