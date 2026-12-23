"""Calls that wait in the disk server while the ones before them come to
nothing: the disk must never be left idle with a call waiting, or its
caller waits for ever."""

import pytest

from tests.kernel import DONE, OPEN_DISK, exit_with, new_disk, run, start
from tests.test_disk import WINDOW, disk_call
from tests.test_files import L

CLIENTS = 5  # processes 2 to 6; the disk server is 1


def wait_all() -> str:
    """Add to s5, for each client in turn, 10 * s5 and 1 if it exited 0."""
    return "li    s5, 0\n" + "".join(
        f"""
        li    a0, SYS_WAIT
        li    a1, {pid}
        sys
        li    t0, 10
        mul   s5, s5, t0
        bnez  a0, 1f
        bnez  a1, 1f
        addi  s5, s5, 1
1:"""
        for pid in range(2, 2 + CLIENTS)
    )


def test_a_write_that_cannot_be_copied_does_not_strand_the_calls_behind_it():
    # Processes 4 and 5 write from a window they have not got, among
    # others' reads: each is E_FAULT when its turn comes, and the server
    # must go on to the next that waits.
    client = f"""
        li    a0, SYS_GETPID
        sys
        mv    s0, a0
        li    s1, 4                    # calls each
        li    t0, 4
        beq   s0, t0, 2f
        li    t0, 5
        beq   s0, t0, 2f
        {WINDOW}
1:      {disk_call("IO_READ", "s0")}
        bnez  a0, 9f
        addi  s1, s1, -1
        bnez  s1, 1b
        j     9f
2:      {disk_call("IO_WRITE", "s0")}
        li    t0, E_FAULT
        bne   a0, t0, 9f
        addi  s1, s1, -1
        bnez  s1, 2b
        li    a0, 0
9:      {exit_with("a0")}
"""
    init = OPEN_DISK + start(1) * CLIENTS + wait_all() + exit_with("s5")
    result = run(init, client, disk_server=True, disk=(new_disk(), 9))
    assert result.exit_code == 0, result.console  # not a deadlock
    assert result.code_of(0) == 11111, result.console


@pytest.mark.parametrize("victim", [2, 4])
def test_a_client_killed_does_not_strand_the_calls_waiting(victim):
    # The victim reads until init sees its read held and kills it, in
    # flight or waiting; every other client's reads still come back.
    client = f"""
        {WINDOW}
        li    a0, SYS_GETPID
        sys
        mv    s0, a0
        li    s1, 4                    # reads each
1:      {disk_call("IO_READ", 1)}
        bnez  a0, 9f
        li    t0, {victim}
        beq   s0, t0, 1b
        addi  s1, s1, -1
        bnez  s1, 1b
9:      {exit_with("a0")}
"""
    init = f"""
        {OPEN_DISK}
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
    result = run(init, client, DONE, disk_server=True, disk=(new_disk(), 4))
    assert result.exit_code == 0, result.console
    assert result.code_of(0) == 11111 - 10 ** (1 + CLIENTS - victim), result.console


def test_a_second_disk_server_says_why_it_cannot_serve():
    # The first drives the disk, so SYS_DRIVE refuses the second, which
    # exits with that and leaves the first serving.
    init = f"""
        {OPEN_DISK}
        {start(3)}
        mv    a1, a0
        li    a0, SYS_WAIT
        sys
        mv    s1, a1
        {WINDOW}
        {disk_call("IO_READ", 1)}
        li    t0, 100
        mul   a0, a0, t0
        add   a0, a0, s1
        {exit_with("a0")}
"""
    result = run(init, disk_server=True, disk=(new_disk(), 4))
    assert result.code_of(0) == L["E_BUSY"], result.console
