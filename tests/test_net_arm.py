"""When the network server arms the device's interrupt: for whoever waits
on the device, and for nobody else, since an armed device keeps the
machine on for as long as any process waits on anything."""

import time

import pytest

from tests.kernel import (
    EXIT,
    OPEN_NET,
    build,
    build_ram_pages,
    exit_with,
    start,
    wait_for,
)
from tests.tcp_peer import run_with_peer
from tests.test_files import L
from tests.test_net import (
    BUFFER,
    FRAME,
    FRAME_LEN,
    RECEIVE,
    SEND,
    net_call,
    run,
)

# A message that nobody will send. (A server asleep in SYS_RECEIVE does not
# count as waiting: it has nobody left to serve.)
WAIT_FOR_EVER = """
        li    a0, SYS_RECV
        sys"""


def spin(count: int) -> str:
    """Time for a child just started to make its call."""
    return f"""
        li    s4, {count}
8:      addi  s4, s4, -1
        bnez  s4, 8b"""


LISTEN_UNTIL_TOLD = f"""
        {net_call("NT_LISTEN")}
        bnez  a0, 9f
1:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        bne   a0, t0, 1b
        li    t0, NOTE_SIGNAL
        bne   a1, t0, 1b
"""


@pytest.mark.parametrize("first", ["", LISTEN_UNTIL_TOLD], ids=["reader", "listener"])
def test_a_frame_from_outside_wakes_who_waits_for_it(first):
    # Nothing but the frame can wake the machine: the child waits for it,
    # and init for the child. Init's own frame tells the test that they do.
    child = f"""
        {first}
        {RECEIVE}
9:      {exit_with("a0")}
{BUFFER}
"""
    init = f"""
        {OPEN_NET}
        {start(1)}
        mv    s5, a0
        {spin(3000)}
        {SEND}
        {wait_for("s5")}
        {exit_with("a1")}
{FRAME}
"""

    def talk(wire):
        wire.settimeout(20)
        assert len(wire.recv(100)) == FRAME_LEN
        time.sleep(0.05)  # until the server has dealt with that send
        wire.send(bytes(40))

    image = build(init, child, net=True)
    result = run_with_peer(image, build_ram_pages(image, False), talk)
    assert result.code_of(0) == 40, result.console  # no deadlock


def test_nobody_on_the_device_leaves_it_unarmed():
    # A frame has gone and come, and init then waits for something else
    # that nobody will do: a deadlock, which an armed device would hide.
    result = run(f"{SEND}\n{RECEIVE}\n{WAIT_FOR_EVER}\n{FRAME}\n{BUFFER}")
    assert "deadlock" in result.console, result.console


def test_a_listener_that_ends_leaves_the_device_unarmed():
    listener = f"{net_call('NT_LISTEN')}\n{exit_with('a0')}"
    result = run(
        f"""
        {start(1)}
        mv    s5, a0
        {wait_for("s5")}
        {SEND}
        {RECEIVE}
        {WAIT_FOR_EVER}
{FRAME}
{BUFFER}
""",
        listener,
    )
    assert "deadlock" in result.console, result.console


def test_a_refused_send_leaves_no_interrupt_behind():
    # The device refuses a frame that is not of octets, and its interrupt
    # is pending until the server acknowledges it. A listener keeps the
    # device armed, so one left pending would come again and again.
    listener = f"""
        {net_call("NT_LISTEN")}
1:      li    a0, SYS_RECEIVE
        sys
        j     1b
"""
    result = run(
        f"""
        {start(1)}
        {spin(3000)}
        li    t0, -1
        la    t1, frame
        st    t0, 0(t1)
        {SEND}
        mv    a1, a0
        {EXIT}
{FRAME}
""",
        listener,
        max_steps=1_000_000,
    )
    assert result.code_of(0) == L["E_IO"], result.console
    assert result.exit_code is not None, "the machine never stopped"


def test_an_ended_child_does_not_keep_the_machine_on_beside_an_armed_device():
    # The listener arms the device and then all sleep in receive, but for a
    # child that has ended and whose parent never asks how: it waits for
    # nothing, so nobody is left to serve and the machine stops.
    receive_for_ever = """
1:      li    a0, SYS_RECEIVE
        sys
        j     1b
"""
    result = run(
        f"{start(1)}\n{start(2)}\n{receive_for_ever}",
        f"{net_call('NT_LISTEN')}\n{receive_for_ever}",
        exit_with("zero"),
        max_steps=1_000_000,
    )
    # Process 1 is the network server, 2 the listener.
    assert "process 3 exited with code 0" in result.console, result.console
    assert result.exit_code == 0, result.console[-300:]


def test_a_frame_nobody_takes_leaves_the_device_unarmed():
    # The listener is told of the frame and does not take it: the server
    # waits for a reader now, not for the device.
    listener = f"""
        {LISTEN_UNTIL_TOLD}
        li    a0, SYS_PUTS
        la    a1, told
        sys
        {WAIT_FOR_EVER}
9:      {exit_with("a0")}
told:   .string "told of it\\n"
"""
    result = run(
        f"""
        {start(1)}
        {spin(3000)}
        {SEND}
        {WAIT_FOR_EVER}
{FRAME}
""",
        listener,
        max_steps=1_000_000,
    )
    assert "told of it" in result.console, result.console
    assert "deadlock" in result.console, result.console
