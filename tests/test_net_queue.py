"""Sends that wait in the network server while the ones before them come
to nothing: the device must never be left idle with a send waiting, or its
caller waits for ever."""

import pytest

from tests.kernel import DONE, exit_with, start
from tests.test_disk_queue import CLIENTS, wait_all
from tests.test_files import L
from tests.test_net import net_call, run

# Long enough that the others' sends come while the device has it.
LONG = 1700
SEND_LONG = f"""
        la    s1, long
        li    s2, {LONG}
        {net_call("NT_SEND", "s1", "s2")}"""
LONG_FRAME = f"long:   .zero {LONG}"


def test_a_send_that_cannot_be_copied_does_not_strand_the_sends_behind_it():
    # Processes 4 and 5 send from past the end of their page, among
    # others' sends: each is E_FAULT when its turn comes, and the server
    # must go on to the next that waits.
    client = f"""
        li    a0, SYS_GETPID
        sys
        mv    s0, a0
        li    s4, 4                    # sends each
        li    t0, 4
        beq   s0, t0, 2f
        li    t0, 5
        beq   s0, t0, 2f
1:      {SEND_LONG}
        bnez  a0, 9f
        addi  s4, s4, -1
        bnez  s4, 1b
        j     9f
2:      li    s1, V_USER + 9842 - 10
        li    s2, {LONG}
        {net_call("NT_SEND", "s1", "s2")}
        li    t0, E_FAULT
        bne   a0, t0, 9f
        addi  s4, s4, -1
        bnez  s4, 2b
        li    a0, 0
9:      {exit_with("a0")}
{LONG_FRAME}
"""
    result = run(start(1) * CLIENTS + wait_all() + exit_with("s5"), client)
    assert result.exit_code == 0, result.console  # not a deadlock
    assert result.code_of(0) == 11111, result.console


def test_a_frame_the_device_refuses_does_not_strand_the_sends_behind_it():
    # Processes 4 and 5 send a frame with a tryte that is no octet, which
    # the device refuses at once: E_IO, and the server goes on.
    client = f"""
        li    a0, SYS_GETPID
        sys
        mv    s0, a0
        li    s4, 4                    # sends each
        li    s5, 0                    # s5: the answer each should get
        li    t0, 4
        beq   s0, t0, 1f
        li    t0, 5
        bne   s0, t0, 2f
1:      li    s5, E_IO
        li    t0, -1
        la    t1, long
        st    t0, 100(t1)
2:      {SEND_LONG}
        bne   a0, s5, 9f
        addi  s4, s4, -1
        bnez  s4, 2b
        li    a0, 0
        j     8f
9:      li    a0, 1
8:      {exit_with("a0")}
{LONG_FRAME}
"""
    result = run(start(1) * CLIENTS + wait_all() + exit_with("s5"), client)
    assert result.exit_code == 0, result.console
    assert result.code_of(0) == 11111, result.console


@pytest.mark.parametrize("victim", [2, 4])
def test_a_client_killed_does_not_strand_the_sends_waiting(victim):
    # The victim sends until init sees its send held and kills it, in
    # flight or waiting; every other client's sends are still answered.
    client = f"""
        li    a0, SYS_GETPID
        sys
        mv    s0, a0
        li    s4, 4                    # sends each
1:      {SEND_LONG}
        bnez  a0, 9f
        li    t0, {victim}
        beq   s0, t0, 1b
        addi  s4, s4, -1
        bnez  s4, 1b
9:      {exit_with("a0")}
{LONG_FRAME}
"""
    init = f"""
        {start(1) * CLIENTS}
1:      li    a0, SYS_YIELD
        sys
        li    a0, SYS_PROC
        li    a1, {victim}
        la    a2, info
        sys
        la    t0, info
        lw    t0, PI_STATE(t0)
        li    t1, ST_REPLY
        bne   t0, t1, 1b
        li    a0, SYS_KILL
        li    a1, {victim}
        li    a2, FOR_SELF
        li    a3, SIGKILL
        sys
        {wait_all()}
        {exit_with("s5")}
        .align 1
info:   .words PROCINFO / 3
"""
    result = run(init, client)
    assert result.exit_code == 0, result.console
    assert result.code_of(0) == 11111 - 10 ** (1 + CLIENTS - victim), result.console


def test_a_second_network_server_says_why_it_cannot_serve():
    # The first drives the device, so SYS_DRIVE refuses the second, which
    # exits with that and leaves the first serving.
    init = f"""
        {start(3)}
        mv    a1, a0
        li    a0, SYS_WAIT
        sys
        mv    s4, a1
        {SEND_LONG}
        li    t0, 100
        mul   a0, a0, t0
        add   a0, a0, s4
        {exit_with("a0")}
{LONG_FRAME}
"""
    result = run(init, DONE)
    assert result.code_of(0) == L["E_BUSY"], result.console
