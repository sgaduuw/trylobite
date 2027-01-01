"""Messages for servers (tryst/kernel/ipc.tst): call, receive and reply, copyin
and copyout while a server holds a call, notices of processes that end,
and the several block windows a server keeps its blocks in."""

import re
from pathlib import Path

import pytest

from tests.kernel import (
    CHECKED,
    CHECKED_STEPS,
    EXIT,
    OPEN_DISK,
    TABLE_PAGES,
    build,
    disk_io,
    exit_with,
    join,
    kernel_with,
    new_disk,
    run,
    run_image,
    thread,
    wait_for,
)
from tests.test_files import PUTN, L, said
from tests.test_signals import RECV_WORD
from tests.test_spawnw import BIG, disk_blocks, loadw, read_into, spawnw_from_window_0
from tools.fs import program_file

E_NOPROC, E_SELF, E_FAULT, E_INVAL = -2, -3, -12, -10  # include/layout.s
E_BADF = L["E_BADF"]


def spawn(program: int, into: str) -> str:
    return f"""
        li    a0, SYS_SPAWN
        li    a1, {program}
        sys
        mv    {into}, a0"""


def _load(word: int | str) -> str:
    """mv for a register, la for a label, li for a number."""
    if re.fullmatch(r"[ast]\d", str(word)):
        return "mv"
    return "la" if str(word).isidentifier() else "li"


def call(pid: str, *words: int | str) -> str:
    regs = "".join(
        f"\n        {_load(w)}    a{2 + i}, {w}" for i, w in enumerate(words)
    )
    return f"""
        li    a0, SYS_CALL
        mv    a1, {pid}{regs}
        sys"""


def printed(*registers: str) -> str:
    """Print each register, in order: putn clobbers a0, a1 and t0..t3."""
    saves = "".join(f"\n        mv    s{5 + i}, {r}" for i, r in enumerate(registers))
    prints = "".join(
        f"\n        mv    a0, s{5 + i}\n        call  putn"
        for i in range(len(registers))
    )
    return saves + prints


@pytest.mark.parametrize("value", [2**33 + 5, -(2**33) - 5])
def test_a_message_past_32_bits_crosses_whole(value):
    # To a receiver asleep in recv, which the child's wait sees to, and
    # through the mailbox, as init sends to itself.
    send = f"li a0, SYS_SEND\n        li a1, 0\n        li a2, {value}\n        sys"
    child = f"""
        .gp   USER_GP
        li    t0, 3000
1:      addi  t0, t0, -1
        bgtz  t0, 1b
        {send}
        li    a1, 0
        li    a0, SYS_EXIT
        sys"""
    result = run(report(spawn(1, "s1"), RECV_WORD, send, RECV_WORD), child)
    assert said(result) == [1, value, 0, value]


# A server that answers each call with (the caller, w1 + w2, w3 * w4, 99)
# and leaves notices aside.
ADDER = """
        .gp   USER_GP
1:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, 1b
        add   t1, a1, a2
        mul   t2, a3, a4
        mv    a1, a0
        mv    a2, a0
        mv    a3, t1
        mv    a4, t2
        li    a5, 99
        li    a0, SYS_REPLY
        sys
        j     1b
"""


def test_a_call_gets_its_reply():
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {call("s1", 1, 2, 3, 4)}
        {printed("a0", "a1", "a2", "a3")}
        li    a1, 0
        {EXIT}
{PUTN}
"""
    result = run(init, ADDER)
    assert said(result) == [0, 3, 12, 99]
    # The server, asleep in receive with nobody left, does not count as
    # stuck: the machine powers off as when every process has exited.
    assert "all processes exited" in result.console


def test_a_server_takes_calls_one_at_a_time_from_many():
    client = f"""
        .gp   USER_GP
        li    a0, SYS_GETPID
        sys
        mv    s2, a0
        li    s1, 1                    # the server
        li    s3, 20
1:      {call("s1", "s2", 1000, "s3", 1)}
        addi  s3, s3, -1
        bnez  s3, 1b
        {exit_with("a1")}                  # the last reply's w1 + w2: pid + 1000
"""
    init = f"""
        {spawn(1, "s1")}
        {spawn(2, "s2")}
        {spawn(2, "s3")}
        {wait_for("s2")}
        mv    s4, a1
        {wait_for("s3")}
        add   a1, a1, s4
        {EXIT}
"""
    result = run(init, ADDER, client, max_steps=5_000_000)
    assert result.code_of(0) == 1002 + 1003


@pytest.mark.skipif(not CHECKED, reason="ptry_fails is a check")
def test_a_receive_that_finds_a_caller_below_it_held_takes_both_in_order():
    # receive takes a caller above it in order, and tries one below it, as a
    # take would be out of order (ipc.tst, design 6). ptry_fails makes each
    # try find the caller's P held, as another hart's would: receive gives its
    # own, takes both lowest first and tests the caller again. init, process
    # 0, calls the server, process 1, once per forced failure; every call is
    # still answered, and the count left at 0 shows each was a try receive made.
    fails = 3
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        li    s2, {fails}
        li    s3, 0
1:      {call("s1", 1, 2, 3, 4)}
        add   s3, s3, a1               # each reply's w1: 1 + 2
        addi  s2, s2, -1
        bnez  s2, 1b
        mv    a1, s3
        {EXIT}
"""
    kernel = kernel_with("data.s", "ptry_fails: .word 0", f"ptry_fails: .word {fails}")
    image = build(init, ADDER, kernel=str(kernel))
    result = run_image(image, max_steps=5_000_000)
    assert result.code_of(0) == 3 * fails  # every call answered
    (left,) = result.words([image.labels["ptry_fails"] + image.symbols["KOFF"]])
    assert left == 0


def test_calls_and_replies_that_cannot_be_made():
    init = f"""
        .gp   USER_GP
        li    s1, 5
        {call("s1", 0)}
        call  putn
        li    s1, 0
        {call("s1", 0)}
        call  putn
        li    a0, SYS_REPLY
        li    a1, 0
        sys
        call  putn
        {spawn(1, "s1")}
        li    a0, SYS_REPLY            # it is not calling
        mv    a1, s1
        sys
        call  putn
        li    a0, SYS_COPYIN
        mv    a1, s1
        li    a2, V_USER
        li    a3, V_USER
        li    a4, 1
        sys
        call  putn
        li    a0, SYS_COPYOUT
        mv    a1, s1
        li    a2, V_USER
        li    a3, V_USER
        li    a4, 1
        sys
        call  putn
        li    a1, 0
        {EXIT}
{PUTN}
"""
    result = run(init, ADDER)
    assert said(result) == [E_NOPROC, E_SELF, *4 * [E_NOPROC]]


def test_a_server_copies_from_and_to_its_caller():
    # The caller names a string and a buffer; the server copies the string
    # in, makes it upper case, and copies it out to the buffer.
    server = """
        .gp   USER_GP
1:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, 1b
        mv    s1, a0                   # s1: the caller
        mv    s2, a2                   # s2: where the result goes
        mv    s3, a3                   # s3: how long it is
        li    a0, SYS_COPYIN
        mv    a2, a1
        la    a3, here
        mv    a1, s1
        mv    a4, s3
        sys
        la    t1, here
        mv    t2, s3
2:      lt    t0, 0(t1)
        li    t3, 'a'
        blt   t0, t3, 3f
        addi  t0, t0, 'A' - 'a'
        st    t0, 0(t1)
3:      addi  t1, t1, 1
        addi  t2, t2, -1
        bnez  t2, 2b
        li    a0, SYS_COPYOUT
        mv    a1, s1
        la    a2, here
        mv    a3, s2
        mv    a4, s3
        sys
        mv    a2, a0                   # the reply: copyout's result
        mv    a1, s1
        li    a0, SYS_REPLY
        sys
        j     1b
here:   .zero 40
"""
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {call("s1", "text", "out", 14)}
        mv    a1, a0
        li    a0, 0
        bnez  a1, 9f
        li    a0, SYS_PUTS
        la    a1, out
        sys
9:      {exit_with("a0")}
text:   .string "shout, please\\n"
out:    .zero 20
"""
    result = run(init, server)
    assert "SHOUT, PLEASE\n" in result.console
    assert result.code_of(0) == 0


def test_a_copy_outside_either_process_copies_nothing():
    # Each call asks for a copy that runs past the caller's page by one
    # tryte; it has no block window there, so nothing is copied at all.
    server = """
        .gp   USER_GP
1:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, 1b
        mv    s1, a0
        mv    t4, a1                   # 0: copyout, 1: copyin, 2: n < 0
        li    a0, SYS_COPYOUT
        li    a4, 3
        bnez  t4, 2f
        mv    a1, s1
        la    a2, here
        li    a3, V_USER + 9840        # its last tryte but one, and past it
        li    a4, 3
        sys
        j     8f
2:      li    a0, SYS_COPYIN
        mv    a1, s1
        li    a2, V_USER + 9840
        la    a3, here
        li    t0, 2
        beq   t4, t0, 3f
        sys
        j     8f
3:      li    a4, -1
        sys
8:      mv    a2, a0
        mv    a1, s1
        li    a0, SYS_REPLY
        sys
        j     1b
here:   .tryte 'a', 'b', 'c'
"""
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {call("s1", 0)}
        call  putn
        {call("s1", 1)}
        call  putn
        {call("s1", 2)}
        call  putn
        li    t0, V_USER + 9840
        lt    a0, 0(t0)                # still 0
        call  putn
        li    a1, 0
        {EXIT}
{PUTN}
"""
    assert said(run(init, server)) == [E_FAULT, E_FAULT, E_FAULT, 0]


def test_a_receiver_hears_of_each_process_that_ends():
    # The server waits for a notice and exits with the number it names.
    server = f"""
1:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        bne   a0, t0, 1b
        li    t0, NOTE_ENDED
        bne   a1, t0, 1b
        {exit_with("a2")}
"""
    init = f"""
        {spawn(1, "s1")}
        li    a0, SYS_YIELD            # let it reach receive first
        sys
        {spawn(2, "s2")}
        {wait_for("s1")}
        sub   a1, a1, s2               # 0 when it named the client
        {EXIT}
"""
    result = run(init, server)
    assert result.code_of(0) == 0


def test_a_parent_hears_of_a_child_that_ended_before_it_received():
    # The child ends while init has never called receive; init's first
    # receive still tells it, as init (tryst/init) relies on for a server that
    # ends while init waits for another's name.
    init = f"""
        {spawn(1, "s1")}
        {wait_for("s1")}                 # it has ended; init never received
        li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        bne   a0, t0, 1f
        li    t0, NOTE_ENDED
        bne   a1, t0, 1f
        sub   a1, a2, s1               # 0 when it named the child
        {EXIT}
1:      li    a1, 99
        {EXIT}
"""
    result = run(init)
    assert result.code_of(0) == 0


def test_a_call_fails_when_its_server_ends():
    # This server takes a call and exits without replying.
    server = f"""
        li    a0, SYS_RECEIVE
        sys
        li    a1, 7
        {EXIT}
"""
    init = f"""
        {spawn(1, "s1")}
        {call("s1", 1)}
        {exit_with("a0")}
"""
    result = run(init, server)
    assert result.code_of(0) == E_NOPROC


def test_a_killed_caller_cannot_be_replied_to():
    # The server takes the call, init kills the caller, and the reply
    # finds nobody waiting.
    server = """
        li    a0, SYS_RECEIVE
        sys
        mv    s1, a0
        li    a0, SYS_SEND             # tell init it holds the call
        li    a1, 0
        li    a2, 1
        sys
        li    a0, SYS_RECV             # wait until init has killed it
        sys
        li    a0, SYS_REPLY
        mv    a1, s1
        sys
        mv    a1, a0
        li    a0, SYS_EXIT
        sys
"""
    client = f"""
        li    s1, 1
        {call("s1", 1)}
        {exit_with("a0")}
"""
    init = f"""
        {spawn(1, "s1")}
        {spawn(2, "s2")}
        li    a0, SYS_RECV
        sys
        li    a0, SYS_KILL
        li    a3, SIGKILL
        mv    a1, s2
        li    a2, FOR_SELF
        sys
        {wait_for("s2")}
        mv    s3, a0                   # WAIT_KILLED
        li    a0, SYS_SEND
        mv    a1, s1
        li    a2, 1
        sys
        {wait_for("s1")}
        li    t0, 10
        mul   a1, a1, t0
        add   a1, a1, s3
        {EXIT}
"""
    result = run(init, server, client)
    assert result.code_of(0) == E_NOPROC * 10 + 2


def window(k: int | str) -> str:
    return f"li a0, SYS_WINDOW\n        li a1, {k}\n        sys"


def disk_call(op: str, block: int, buffer: str) -> str:
    """A call to the disk server: op on block, through buffer, on the
    disk's descriptor, which the program opens first (OPEN_DISK)."""
    return disk_io(op, block, buffer)


def test_block_windows_hold_a_block_each():
    # Windows 0 and 2 made, blocks 1 and 2 read into them, block 1 written
    # back from window 2; then window 9, which there cannot be, and a
    # read into window 1, which there is not.
    program = f"""
        .gp   USER_GP
        {OPEN_DISK}
        {window(0)}
        {window(2)}
        {disk_call("IO_READ", 1, "V_BLOCK")}
        li    t0, V_BLOCK
        li    t1, 11
        sw    t1, 0(t0)
        {disk_call("IO_READ", 2, "V_BLOCK + 2 * PAGE")}
        li    t0, V_BLOCK + 2 * PAGE
        li    t1, 22
        sw    t1, 0(t0)
        {disk_call("IO_WRITE", 1, "V_BLOCK + 2 * PAGE")}
        {disk_call("IO_READ", 1, "V_BLOCK")}
        li    t0, V_BLOCK              # block 1 again: now 22
        lw    a0, 0(t0)
        call  putn
        {window("NWIN")}
        call  putn
        {disk_call("IO_READ", 1, "V_BLOCK + PAGE")}
        call  putn
        li    a0, SYS_PUTS             # the window between is not there
        li    a1, V_BLOCK + PAGE
        sys
        call  putn
        li    a1, 0
        {EXIT}
{PUTN}
"""
    result = run(program, disk=(new_disk(), 4), disk_server=True)
    assert said(result) == [22, E_INVAL, E_FAULT, -2]


def test_block_windows_are_freed_with_their_process():
    # Each child takes every window, 13 pages with its own four; with 27
    # pages past the images' start (22 after the disk server's 5), 35 on
    # the layout of 3 kernel code pages, only one fits at a time, so the
    # second needs the first's back.
    child = """
        li    s1, NWIN
1:      addi  s1, s1, -1
        li    a0, SYS_WINDOW
        mv    a1, s1
        sys
        bnez  a0, 9f
        bnez  s1, 1b
9:      mv    a1, a0
        li    a0, SYS_EXIT
        sys
"""
    init = f"""
        li    s3, 3
1:      {spawn(1, "s1")}
        bltz  s1, 9f
        {wait_for("s1")}
        bnez  a1, 9f
        addi  s3, s3, -1
        bnez  s3, 1b
        li    s1, 0
9:      {exit_with("s1")}
"""
    result = run(
        init, child, ram_pages=L["P_PROG0"] + 27 + TABLE_PAGES, disk_server=True
    )
    assert result.code_of(0) == 0
    assert [c for p, c in result.exits() if p != 0] == [0, 0, 0]


# --- notify and alarm ------------------------------------------------------------


def test_notify_gives_one_notice_however_often_it_came():
    # Init notifies the server twice while it sleeps; its receive then
    # gives one NOTE_SIGNAL naming init, and the next gives the alarm, not
    # a second notice.
    server = """
        .gp   USER_GP
        csrr  a1, time
        li    t0, 3000
        add   a1, a1, t0
        li    a2, 0                    # the time's high word
        li    a0, SYS_SLEEP
        sys
        li    a0, SYS_RECEIVE
        sys
        li    s1, 1000                 # s1: 1000 for a notice not the kernel's
        li    t0, FROM_KERNEL
        bne   a0, t0, 1f
        li    s1, 0
1:      li    t0, 100
        mul   t0, a1, t0
        add   s1, s1, t0
        li    t0, 10
        mul   t0, a2, t0
        add   s1, s1, t0
        csrr  a1, time
        addi  a1, a1, 100
        li    a0, SYS_ALARM
        li    a2, 0                    # the time's high word
        li    a3, ALARM_NOTICE
        sys
        add   s1, s1, a0
        li    a0, SYS_RECEIVE
        sys
        add   s1, s1, a1               # NOTE_ALARM
        mv    a1, s1
        li    a0, SYS_EXIT
        sys
"""
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        li    a0, SYS_NOTIFY
        mv    a1, s1
        sys
        call  putn
        li    a0, SYS_NOTIFY
        mv    a1, s1
        sys
        call  putn
        li    a0, SYS_NOTIFY           # itself
        li    a1, 0
        sys
        call  putn
        li    a0, SYS_NOTIFY           # nobody
        li    a1, NPROC - 1
        sys
        call  putn
        {wait_for("s1")}
        mv    a0, a1
        call  putn
        li    a1, 0
        {EXIT}
{PUTN}
"""
    result = run(init, server)
    assert said(result) == [0, 0, E_SELF, E_NOPROC, 304], result.console


def test_an_alarm_due_at_every_receive_does_not_starve_a_notification():
    # Init notifies the server once. The server then sets an alarm long
    # past before each of four receives, and sleeps so that it rings: an
    # alarm and the notification wait at every receive. Receive takes the
    # kinds of notice in turn, from the kind after the one it gave last, so
    # the notification comes second, after one alarm; taken in a fixed
    # order it would never come (#234: ipd's retransmit alarm, due again
    # by each receive, kept netd's notice of a frame from it). The code:
    # ten for each alarm before it, and which receive gave it (0: none).
    server = f"""
        .gp   USER_GP
        {sleep_for(3000)}
        li    s2, 0                    # s2: alarms so far
        li    s3, 1                    # s3: the receive, from 1
1:      li    a0, SYS_ALARM
        li    a1, 0                    # long past
        li    a2, 0
        li    a3, ALARM_NOTICE
        sys
        {sleep_for(3000)}
        li    a0, SYS_RECEIVE
        sys
        li    t0, NOTE_SIGNAL
        beq   a1, t0, 2f
        addi  s2, s2, 10
        addi  s3, s3, 1
        li    t0, 5
        blt   s3, t0, 1b
        li    s3, 0
2:      add   a1, s2, s3
        li    a0, SYS_EXIT
        sys
"""
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        li    a0, SYS_NOTIFY
        mv    a1, s1
        sys
        {wait_for("s1")}
        mv    a0, a1
        call  putn
        li    a1, 0
        {EXIT}
{PUTN}
"""
    result = run(init, server)
    assert said(result) == [12], result.console


def sleep_for(ticks: int) -> str:
    """Sleep `ticks` from now; clobbers a0 to a2 and t0."""
    return f"""csrr  a1, time
        li    t0, {ticks}
        add   a1, a1, t0
        li    a2, 0
        li    a0, SYS_SLEEP
        sys"""


def test_an_alarm_wakes_receive_once_its_time_has_come():
    # A later alarm replaces an earlier one, NO_ALARM cancels, and the
    # alarm alone keeps the machine on: nobody is stuck while it is set.
    # The first alarm is due well after its own call returns: at 3 harts in a
    # build with checks that call took 1,822 ticks (MEASURED, detrytus
    # a193b20, 2026-12-27), so a 1,000 tick alarm rang before it was replaced.
    program = """
        .gp   USER_GP
        csrr  s0, time
        li    t0, 20000                # far enough that this call ends first:
        add   a1, s0, t0               # it took 1,822 ticks at 3 harts, checked
        li    a0, SYS_ALARM            # replaced below
        li    a2, 0                    # the time's high word
        li    a3, ALARM_NOTICE
        sys
        li    t0, 50000
        add   s0, s0, t0               # s0: when it rings
        mv    a1, s0
        li    a0, SYS_ALARM
        li    a2, 0                    # the time's high word
        li    a3, ALARM_NOTICE
        sys
        li    a0, SYS_RECEIVE
        sys
        csrr  t0, time
        li    s1, 0
        bge   t0, s0, 1f
        li    s1, 1000                 # rang early
1:      li    t0, FROM_KERNEL
        beq   a0, t0, 1f
        addi  s1, s1, 100
1:      add   s1, s1, a1               # NOTE_ALARM
        csrr  a1, time
        addi  a1, a1, 100
        li    a0, SYS_ALARM
        li    a2, 0                    # the time's high word
        li    a3, ALARM_NOTICE
        sys
        li    a0, SYS_ALARM
        li    a2, 0                    # the time's high word
        li    a3, ALARM_NOTICE
        li    a1, NO_ALARM
        sys
        add   a1, s1, a0
        li    a0, SYS_EXIT             # nothing left set: the machine stops
        sys
"""
    result = run(program)
    assert result.code_of(0) == 4, result.console
    assert "all processes exited" in result.console


# --- receive's order -------------------------------------------------------------
#
# receive takes the callers waiting for it round robin by slot: the first
# calling one after the one it took last (PCB_TURN), wrapping past the
# table's end. These tests pin that order, with init as the server, so a
# change to how receive finds its callers cannot change it unnoticed.

# A caller: it waits for init's word, then calls init, process 0, and exits
# with what the call returned.
CALLER = f"""
        li    a0, SYS_RECV
        sys
        li    a0, SYS_CALL
        li    a1, 0
        li    a2, 0
        li    a3, 0
        sys
        {exit_with("a0")}
"""

# CALLER, but it catches SIGUSR1, and calls again when that cuts its call
# short: its first call's w1 is 1; the second's w1 is 2 and its w2 what the
# first returned.
CATCHER = f"""
        .gp   USER_GP
        li    a0, SYS_SIGACTION
        li    a1, SIGUSR1
        li    a2, SIG_CATCH
        la    a3, ct_handler
        sys
        li    a0, SYS_RECV
        sys
        li    a0, SYS_CALL
        li    a1, 0
        li    a2, 1
        li    a3, 0
        sys
        mv    a3, a0
        li    a0, SYS_CALL
        li    a1, 0
        li    a2, 2
        sys
        {exit_with("a0")}
ct_handler:
        li    a0, SYS_SIGRETURN
        sys
"""


def go(pid: str) -> str:
    """Give the caller in register pid init's word: it calls."""
    return f"li a0, SYS_SEND\n        mv a1, {pid}\n        li a2, 1\n        sys"


def calling(*pids: str) -> str:
    """Wait until each process named, by register, is calling (ST_CALL),
    as proc reports it."""
    return "".join(
        f"""
6:      li    a0, SYS_YIELD
        sys
        li    a0, SYS_PROC
        mv    a1, {pid}
        la    a2, pinfo
        sys
        la    t0, pinfo
        lw    t0, PI_STATE(t0)
        li    t1, ST_CALL
        bne   t0, t1, 6b"""
        for pid in pids
    )


def serve(n: int, *words: str) -> str:
    """Receive n calls, leaving notices aside, and print each caller and
    the call's words named (a1, a2), then reply 0."""
    prints = "".join(
        f"\n        mv    a0, s{7 + k}\n        call  putn" for k in range(len(words))
    )
    saves = "".join(f"\n        mv    s{7 + k}, {w}" for k, w in enumerate(words))
    return f"""
        li    s0, {n}
7:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, 7b
        mv    s6, a0{saves}
        call  putn{prints}
        li    a0, SYS_REPLY
        mv    a1, s6
        li    a2, 0
        sys
        addi  s0, s0, -1
        bnez  s0, 7b"""


# Then nobody else calls: with an alarm set, receive gives the alarm, not
# a call (endings of the callers it served are passed over). Prints -1,
# FROM_KERNEL, or the caller that did call.
# The alarm is well after the callers' exits. With checks once the records
# have locks (#234, B4c-2a), the retry that
# test_a_system_call_on_a_process_page_table_panics needs comes from it,
# most likely as the exits now run before init's last receive at one hart
# (not traced). Measured 2026-12-28 with checks: that
# test fails with the alarm up to 70,000 ticks away and passes from 90,000;
# on main, whose retry came from an ending, it passes from 1,000.
QUIET = """
        csrr  a1, time
        li    t0, 200000
        add   a1, a1, t0
        li    a0, SYS_ALARM
        li    a2, 0                    # the time's high word
        li    a3, ALARM_NOTICE
        sys
8:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        bne   a0, t0, 9f
        li    t0, NOTE_ALARM
        bne   a1, t0, 8b
9:      call  putn"""

# init's data for calling() and putn: one per build.
SERVER_DATA = f"""
        li    a1, 0
        {EXIT}
        .align 1
pinfo:  .words PROCINFO / 3
{PUTN}
"""


def spawns(program: int, *into: str) -> str:
    return "".join(spawn(program, r) for r in into)


# Callers in slots 1 to 5. Slot 3 is taken alone first; then 1, 2, 4 and
# 5 wait together, and come in the order after 3, wrapping: 3, 4, 5, 1, 2.
ROUND_ROBIN = f"""
        .gp   USER_GP
        {spawns(1, "s1", "s2", "s3", "s4", "s5")}
        {go("s3")}
        {calling("s3")}
        {serve(1)}
        {go("s1")}
        {go("s2")}
        {go("s4")}
        {go("s5")}
        {calling("s1", "s2", "s4", "s5")}
        {serve(4)}
        {QUIET}
{SERVER_DATA}
"""


def test_receive_takes_callers_round_robin_after_the_last_one():
    result = run(ROUND_ROBIN, CALLER)
    assert said(result) == [3, 4, 5, 1, 2, -1], result.console


def test_receive_wraps_from_the_last_slots_to_the_first():
    # Spawn and wait until slot 239 is handed out; the callers then get
    # 240, 241 and 242, and wrap to 1 and 2 (init has 0). 241 is taken
    # alone first: the others come in the order after it.
    init = f"""
        .gp   USER_GP
1:      {spawn(2, "s1")}
        {wait_for("s1")}
        li    t0, NPROC - 4
        bne   s1, t0, 1b
        {spawns(1, "s1", "s2", "s3", "s4", "s5")}
        {go("s2")}
        {calling("s2")}
        {serve(1)}
        {go("s1")}
        {go("s3")}
        {go("s4")}
        {go("s5")}
        {calling("s1", "s3", "s4", "s5")}
        {serve(4)}
        {QUIET}
{SERVER_DATA}
"""
    result = run(init, CALLER, max_steps=40_000_000)
    assert said(result) == [241, 242, 1, 2, 240, -1], result.console


def test_a_waiting_caller_killed_is_never_received():
    init = f"""
        .gp   USER_GP
        {spawns(1, "s1", "s2", "s3")}
        {go("s1")}
        {go("s2")}
        {go("s3")}
        {calling("s1", "s2", "s3")}
        li    a0, SYS_KILL
        mv    a1, s2
        li    a2, FOR_SELF
        li    a3, SIGKILL
        sys
        {wait_for("s2")}
        {serve(2)}
        {QUIET}
{SERVER_DATA}
"""
    result = run(init, CALLER)
    assert said(result) == [1, 3, -1], result.console


@pytest.mark.skipif(not CHECKED, reason="ptry_fails is a check")
@pytest.mark.parametrize(
    ("sig", "program", "then", "served", "heard"),
    [
        ("SIGKILL", 1, wait_for("s2"), serve(2), [1, 3]),  # thread::end readies it
        (  # wake_one does
            "SIGUSR1",
            2,
            calling("s2"),
            serve(3, "a1", "a2"),
            [1, 0, 0, 2, 2, L["E_INTR"], 3, 0, 0],
        ),
    ],
)
def test_a_queued_caller_cut_short_takes_its_servers_lock_in_order(
    sig, program, then, served, heard
):
    # A caller queued at a server below it (init, process 0) is made ready
    # by a kill or a caught signal, which unmarks the server's calling set
    # and so needs both locks (Proc::lock_peer). ptry_fails makes the try of
    # the server's find it held, as another hart's would: lock_peer gives
    # the caller's, takes both lowest first and tests the call again. The
    # count left at 0 shows the try was made.
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {spawn(program, "s2")}
        {spawn(1, "s3")}
        {go("s1")}
        {go("s2")}
        {go("s3")}
        {calling("s1", "s2", "s3")}
        li    a0, SYS_KILL
        mv    a1, s2
        li    a2, FOR_SELF
        li    a3, {sig}
        sys
        {then}
        {served}
        {QUIET}
{SERVER_DATA}
"""
    kernel = kernel_with("data.s", "ptry_fails: .word 0", "ptry_fails: .word 1")
    image = build(init, CALLER, CATCHER, kernel=str(kernel))
    result = run_image(image)
    assert said(result) == [*heard, -1], result.console
    (left,) = result.words([image.labels["ptry_fails"] + image.symbols["KOFF"]])
    assert left == 0


def test_a_call_cut_short_by_a_signal_is_received_once_when_made_again():
    # Slot 2 catches SIGUSR1: its waiting call gets E_INTR, and it calls
    # again. Init receives that second call once, in slot order, and
    # never the first.
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {spawn(2, "s2")}
        {spawn(1, "s3")}
        {go("s1")}
        {go("s2")}
        {go("s3")}
        {calling("s1", "s2", "s3")}
        li    a0, SYS_KILL
        mv    a1, s2
        li    a2, FOR_SELF
        li    a3, SIGUSR1
        sys
        {calling("s2")}
        {serve(3, "a1", "a2")}
        {QUIET}
{SERVER_DATA}
"""
    result = run(init, CALLER, CATCHER)
    assert said(result) == [1, 0, 0, 2, 2, L["E_INTR"], 3, 0, 0, -1], result.console


def test_a_server_that_ends_fails_each_waiting_call_once():
    # The server, process 1, takes one call and holds it; the other two
    # wait. When it exits, each of the three calls fails with E_NOPROC.
    server = f"""
        li    a0, SYS_RECEIVE
        sys
        li    a0, SYS_SEND             # tell init it holds a call
        li    a1, 0
        li    a2, 1
        sys
        li    a0, SYS_RECV             # until init has seen the others wait
        sys
        li    a1, 7
        {EXIT}
"""
    client = f"""
        li    s1, 1
        {call("s1", 0)}
        {exit_with("a0")}
"""
    blocked = "".join(
        f"""
6:      li    a0, SYS_YIELD
        sys
        li    a0, SYS_PROC
        mv    a1, {pid}
        la    a2, pinfo
        sys
        la    t0, pinfo
        lw    t0, PI_STATE(t0)
        li    t1, ST_CALL
        beq   t0, t1, 5f
        li    t1, ST_REPLY
        bne   t0, t1, 6b
5:"""
        for pid in ("s2", "s3", "s4")
    )
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {spawns(2, "s2", "s3", "s4")}
        li    a0, SYS_RECV
        sys
        {blocked}
        {go("s1")}
        {wait_for("s1")}
        {wait_for("s2")}
        {wait_for("s3")}
        {wait_for("s4")}
{SERVER_DATA}
"""
    result = run(init, server, client)
    assert result.code_of(1) == 7, result.console
    for pid in (2, 3, 4):
        assert result.code_of(pid) == E_NOPROC, result.console


def test_a_child_abandoned_while_loading_is_never_received_as_a_caller():
    # Init is the server, process 0: a record zeroed for a new process
    # names it as PCB_PEER. The abandoned child sits between two callers,
    # in slot 3; init receives the two, and nothing else.
    disk, _, every = disk_blocks(8, big=program_file(BIG))
    init = f"""
        .gp   USER_GP
        {OPEN_DISK}
        {spawn(1, "s1")}
{read_into(0, every["big"][0])}
        li    s2, FOR_SELF
{spawnw_from_window_0("s2")}
        mv    s2, a0
        {spawn(1, "s3")}
{loadw("s2", "LOADW_ABANDON")}
        call  putn
        {go("s1")}
        {go("s3")}
        {calling("s1", "s3")}
        {serve(2)}
        {QUIET}
{SERVER_DATA}
"""
    result = run(init, CALLER, disk=disk, disk_server=True)
    assert said(result) == [0, 2, 4, -1], result.console


def kernel_with_bounds(lo: int, hi: int) -> Path:
    """The kernel, but each system call starts by setting the caller's own
    calling slots to lo and hi, whatever mark_calling kept."""
    return kernel_with(
        "syscall.s",
        "syscall_again:",
        f"""syscall_again:
        li    t0, {lo}
        sw    t0, PCB_CALL_LO(s0)
        li    t0, {hi}
        sw    t0, PCB_CALL_HI(s0)""",
    )


@pytest.mark.parametrize(
    "lo, hi",
    [
        (1, 0),  # empty: receive finds nobody in them
        (-5, 1000),  # outside the table: clamped, never walked past it
    ],
    ids=["empty", "out-of-range"],
)
def test_receive_finds_callers_its_bounds_leave_out(lo, hi):
    # ROUND_ROBIN on a kernel whose servers' calling slots are always
    # wrong: receive still serves each caller, once, in the same order,
    # by its walk of the whole table when they hold nobody, and within
    # the table's slots whatever numbers they hold.
    image = build(ROUND_ROBIN, CALLER, kernel=str(kernel_with_bounds(lo, hi)))
    result = run_image(image)
    assert said(result) == [3, 4, 5, 1, 2, -1], result.console


def receive_steps(calls: int) -> int:
    """Steps of a run, at one hart, in which the server, process 1, first
    takes one call each from processes 2 to 240 in turn, the last of
    which leaves the table's last slots, and then `calls` calls from
    init, in slot 0."""
    client = f"""
        li    s1, 1
        {call("s1", 0)}
        {exit_with("zero")}
"""
    init = f"""
        .gp   USER_GP
        {spawn(1, "s2")}
1:      {spawn(2, "s1")}
        {wait_for("s1")}
        li    t0, NPROC - 3
        bne   s1, t0, 1b
        li    s3, {calls}
2:      {call("s2", 1, 2, 3, 4)}
        addi  s3, s3, -1
        bnez  s3, 2b
        li    a1, 0
        {EXIT}
"""
    result = run(init, ADDER, client, harts=1, max_steps=60_000_000)
    assert result.code_of(0) == 0, result.console
    return result.steps


# Steps a call of receive_steps' second part may take. Measured
# 2026-12-27 (SCHED, #234; detrytus eaed8c1), plain and with checks
# (FSD_CHECKS): 1,849 and 2,370 with receive walking slot 0 alone, 4,007 and
# 7,648 with call keeping slot 240 in (no reset when nobody calls). One bound
# serves both builds, between the larger of the first and the smaller of the
# second. A faster kernel leaves room under it for the walk to come back
# unseen (the bound of 2026-12-03 no longer caught it), and each lock the
# call path gains moves the first up, so measure all four again when either
# has moved much. Measured again 2026-12-27 with the calling set (B4b),
# walked where it was the records: 1,778 and 2,409, and 4,417 and 6,248
# with PCB_CALL_HI never reset, so the bound stands. Measured 2026-12-28
# with the records' locks on the call path (B4c-2a; detrytus 2828e87, whose
# tail calls make each lock one call): 1,961 and 2,834, and 4,600 and 6,673
# with PCB_CALL_HI never reset.
# Measured 2026-12-28 with every write to a record asserting its lock in
# checked builds (#234, B4c-3; detrytus 2828e87), plain and with checks:
# 1,953 and 5,928, and 4,592 and 9,709 with PCB_CALL_HI never reset. Checks
# now cost more than the walk, so each build has its bound, between its two.
STEPS_PER_CALL = 7_800 if CHECKED else 3_700


# It runs at one hart whatever the suite's count: a second copy would
# repeat the first.
@pytest.mark.parametrize("harts", [1], indirect=True)
def test_receive_walks_only_the_slots_calling_now():
    # Init's calls come after one from slot 240: receive walks slot 0
    # alone for each, not 1 to 240 as well. A walk that narrows no more
    # fails; one that moves a little with the rest of the kernel does not.
    per_call = (receive_steps(60) - receive_steps(20)) / 40
    assert per_call < STEPS_PER_CALL, per_call


def notice_steps(rounds: int) -> int:
    """Steps of a run, at one hart, in which init notifies ADDER (process
    1) and then calls it, `rounds` times: ADDER takes the notice, then the
    call, replies, and receives again with nothing left."""
    init = f"""
        .gp   USER_GP
        {spawn(1, "s2")}
        li    s3, {rounds}
2:      li    a0, SYS_NOTIFY
        mv    a1, s2
        sys
        {call("s2", 1, 2, 3, 4)}
        addi  s3, s3, -1
        bnez  s3, 2b
        li    a1, 0
        {EXIT}
"""
    result = run(init, ADDER, harts=1, max_steps=60_000_000)
    assert result.code_of(0) == 0, result.console
    return result.steps


# Steps a round of notice_steps may take. Measured 2026-12-25: 3,713
# with receive walking PCB_CLOSED, PCB_SIGNALS and PCB_NOTES (81 words
# each) once more after the notice to find none left, 2,255 with
# PCB_NFLAGS saying none is. Measured 2026-12-27: 2,490 on main, 3,005
# with the leaf locks (#234, B1), each pass taking its hart's H twice;
# the walk would add about the 1,458 again (not measured with them).
# Measured 2026-12-27 with the calling set (#234, B4b; detrytus eaed8c1):
# 2,972, and 3,729 with checks (FSD_CHECKS), whose asserts on the set
# cost some 100; with the walk back, 4,454 and 5,211. The bound sits
# about halfway between the second and the third. Measured 2026-12-28
# with the records' locks (B4c-2a; detrytus 2828e87): 3,149 and 4,186, and
# with the walk back 4,631 and 5,668. Measured 2026-12-28 with notify taking
# the record's lock (B4c-2b-1): 3,193 and 4,507, and with the walk back
# 4,675 and 5,989. Checks now cost more than the walk
# saves, so each build has its bound, about halfway between its two.
# Measured 2026-12-28 with every write to a record asserting its lock in
# checked builds (#234, B4c-3; detrytus 2828e87), 3,159 and 7,997, and with
# the walk back 4,641 and 9,533. Measured 2026-12-30 with receive taking
# the kinds of notice in turn (take_notice, PCB_NOTE_NEXT): 3,278 and 8,243,
# against 3,205 and 8,062 on main then. Measured 2026-12-29 with call,
# receive and reply run without K (#234, C1b; detrytus 2828e87): 3,479 and
# 8,785, and with the walk back 4,961 and 10,321. A receive woken in its
# sleep runs again giving K, in a counters window of its own, and takes K
# after.
# Measured 2026-12-30 with both, C1b on #460: 3,563 and 8,884 (the walk
# back not measured again).
STEPS_PER_NOTICE = 9_500 if CHECKED else 4_200


@pytest.mark.parametrize("harts", [1], indirect=True)
def test_receive_after_the_last_notice_walks_no_flags():
    # A notice taken, receive does not walk the notice flags again to
    # learn that none is left: PCB_NFLAGS counts them.
    per_round = (notice_steps(60) - notice_steps(20)) / 40
    assert per_round < STEPS_PER_NOTICE, per_round


# --- a stopped caller's queued call --------------------------------------------
#
# receive never hands a server a call that is still queued (ST_CALL) from
# a process that is stopped or held (signal::halted): a stopped job must
# not have a call taken that hands it what comes for whoever runs next,
# such as console input typed after Ctrl-Z. The call stays queued, whole,
# and SIGCONT wakes the server to take it (signal::unpark). The caller is
# program 1: it waits for init's word, the process to call, calls it with
# 7, 8, 9 and 10, and exits with what the call returned.

QUEUED_CALLER = f"""
        .gp   USER_GP
        li    a0, SYS_RECV                 # a1: whom to call
        sys
        li    a0, SYS_CALL
        li    a2, 7
        li    a3, 8
        li    a4, 9
        li    a5, 10
        sys
        mv    a1, a0
        {EXIT}
"""

QPINFO = """
        .align 1
pinfo:  .words PROCINFO / 3
"""


def report(*steps: str) -> str:
    """A program that does each step, printing the a0 it leaves, then
    exits (tests/test_files.py's, with a process record to read)."""
    body = "\n".join(f"{step}\n        call  putn" for step in steps)
    return f"""
        .gp   USER_GP
{body}
        li    a1, 0
        {EXIT}
{PUTN}
{QPINFO}
"""


def tell(pid: str, value: int | str) -> str:
    load = "mv" if re.fullmatch(r"[ast]\d", str(value)) else "li"
    return (
        f"li a0, SYS_SEND\n        mv a1, {pid}\n        {load} a2, {value}\n"
        "        sys\n        mv a0, zero"
    )


def until_state(pid: str, *states: str) -> str:
    """Wait until process pid is in one of states; a0 = the state."""
    tests = "".join(
        f"\n        li    t1, {s}\n        beq   a0, t1, 2f" for s in states
    )
    return f"""
1:      li    a0, SYS_YIELD
        sys
        li    a0, SYS_PROC
        mv    a1, {pid}
        la    a2, pinfo
        sys
        lw    a0, pinfo + PI_STATE{tests}
        j     1b
2:"""


def signal(sig: str, pid: str) -> str:
    return (
        f"li a0, SYS_KILL\n        mv a1, {pid}\n        li a2, FOR_SELF\n"
        f"        li a3, {sig}\n        sys"
    )


# A receive with an alarm set a little ahead, passing over endings: a0 =
# what it gave, as caller * 1000 + its first word (so -996 for the
# alarm's notice). Further ahead with checks, as slower (CHECKED_STEPS): a
# notice due first came after it there (#234, B4c-3).
ALARMED_RECEIVE = f"""
        csrr  a1, time
        li    t0, {3000 * CHECKED_STEPS}
        add   a1, a1, t0
        li    a0, SYS_ALARM
        li    a2, 0                    # the time's high word
        li    a3, ALARM_NOTICE
        sys
3:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        bne   a0, t0, 4f
        li    t0, NOTE_ENDED
        beq   a1, t0, 3b
4:      li    t0, 1000
        mul   a0, a0, t0
        add   a0, a0, a1"""
ALARM = -1000 + 4  # FROM_KERNEL * 1000 + NOTE_ALARM

# Receive a call, passing over notices (callers that exited end); a0 =
# caller * 10,000 + its four words as digits, and s4 keeps the caller.
TAKE_CALL = """
5:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, 5b
        mv    s4, a0
        li    t0, 10
        mul   t1, a1, t0
        add   t1, t1, a2
        mul   t1, t1, t0
        add   t1, t1, a3
        mul   t1, t1, t0
        add   t1, t1, a4
        li    t0, 10000
        mul   a0, a0, t0
        add   a0, a0, t1"""
REPLY_42 = "li a0, SYS_REPLY\n        mv a1, s4\n        li a2, 42\n        sys"


def taken(pid: int) -> int:
    """TAKE_CALL's a0 for QUEUED_CALLER's call from pid."""
    return pid * 10_000 + 7 * 1000 + 8 * 100 + 9 * 10 + 10


def queued_and_stopped(pid: str, target: str | int = 0) -> list[str]:
    """Tell pid whom to call, wait until its call is queued, stop it."""
    return [tell(pid, target), until_state(pid, "ST_CALL"), signal("SIGSTOP", pid)]


def test_a_stopped_callers_queued_call_waits_whole_for_sigcont():
    # init, the server, has not received when the caller stops: its
    # receive gives the alarm, not the call. After SIGCONT it takes the
    # call, its words intact, once.
    init = report(
        spawn(1, "s1"),
        *queued_and_stopped("s1"),
        ALARMED_RECEIVE,
        signal("SIGCONT", "s1"),
        TAKE_CALL,
        REPLY_42,
        f"{wait_for('s1')}\n        mv a0, a1",
    )
    result = run(init, QUEUED_CALLER)
    assert said(result) == [
        *(1, 0, L["ST_CALL"], L["KILL_STOPPED"], ALARM, L["KILL_CAUGHT"]),
        *(taken(1), 0, 42),
    ], result.console


def test_receive_passes_over_a_stopped_caller_to_the_others():
    # A (slot 1) is stopped with its call queued; B and C call too. init
    # takes B's, then C's, then nothing (its alarm), and A's after SIGCONT.
    init = report(
        spawn(1, "s1"),
        spawn(1, "s2"),
        spawn(1, "s3"),
        *queued_and_stopped("s1"),
        tell("s2", 0),
        until_state("s2", "ST_CALL"),
        tell("s3", 0),
        until_state("s3", "ST_CALL"),
        TAKE_CALL,
        REPLY_42,
        TAKE_CALL,
        REPLY_42,
        ALARMED_RECEIVE,
        signal("SIGCONT", "s1"),
        TAKE_CALL,
        REPLY_42,
        f"{wait_for('s1')}\n        mv a0, a1",
    )
    result = run(init, QUEUED_CALLER)
    out = said(result)
    assert out[:9] == [1, 2, 3, 0, L["ST_CALL"], L["KILL_STOPPED"], 0, L["ST_CALL"], 0]
    assert out[9:] == [
        *(L["ST_CALL"], taken(2), 0, taken(3), 0, ALARM, L["KILL_CAUGHT"]),
        *(taken(1), 0, 42),
    ], result.console


def test_receive_laps_for_a_caller_beside_a_stopped_one_its_bounds_leave_out():
    # receive skips the lap of the table only when every caller counted
    # is halted in its calling slots. Here they are wrong, slots 1 and 2
    # alone (kernel_with_bounds): the stopped caller is in slot 1, and
    # slot 2 calls another process, which never receives. The caller in
    # slot 3, outside them, is still found by the lap and taken.
    init = report(
        *(spawn(1, s) for s in ("s1", "s2", "s3", "s4")),
        *queued_and_stopped("s1"),
        tell("s2", "s4"),
        until_state("s2", "ST_CALL"),
        tell("s3", 0),
        until_state("s3", "ST_CALL"),
        ALARMED_RECEIVE + "\n        li t0, 1000\n        div s4, a0, t0",
        REPLY_42,
        signal("SIGKILL", "s1"),
        signal("SIGKILL", "s2"),
        f"{wait_for('s3')}\n        mv a0, a1",
    )
    image = build(init, QUEUED_CALLER, kernel=str(kernel_with_bounds(1, 2)))
    out = said(run_image(image))
    assert out == [
        *(1, 2, 3, 4, 0, L["ST_CALL"], L["KILL_STOPPED"]),
        *(0, L["ST_CALL"], 0, L["ST_CALL"]),
        *(3 * 1000 + 7, 0, 0, 0, 42),
    ], out


# Program 2 for idle_receive_steps: told n, it notifies init n times,
# yielding after each, so that init, at one hart, takes each notice and
# then receives again with nothing to take.
ROUSER = f"""
        .gp   USER_GP
        li    a0, SYS_RECV
        sys
        mv    s1, a1
1:      li    a0, SYS_NOTIFY
        li    a1, 0
        sys
        li    a0, SYS_YIELD
        sys
        addi  s1, s1, -1
        bnez  s1, 1b
        li    a1, 0
        {EXIT}
"""


def idle_receive_steps(rouses: int, stopped: bool) -> int:
    """Steps of a run, at one hart, in which init, the server, is roused
    `rouses` times and receives with nothing to take after each; with
    stopped, while a stopped caller's call waits for it."""
    queue = "\n        ".join(queued_and_stopped("s1")) if stopped else ""
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {queue}
        {spawn(2, "s2")}
        {tell("s2", rouses)}
        li    s3, {rouses}
1:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        bne   a0, t0, 1b
        li    t0, NOTE_SIGNAL
        bne   a1, t0, 1b
        addi  s3, s3, -1
        bnez  s3, 1b
        {signal("SIGKILL", "s1")}
        {wait_for("s1")}
        {wait_for("s2")}
        li    a1, 0
        {EXIT}
{QPINFO}
"""
    result = run(init, QUEUED_CALLER, ROUSER, harts=1)
    assert result.exit_code == 0, result.console
    return result.steps


# Steps a rouse of idle_receive_steps may take with a stopped caller
# waiting. Measured 2026-12-25: 1,699 with no caller; with a stopped one,
# 3,990 when an idle receive walked the calling slots and then the whole
# table, 1,799 with it skipping the lap. The bound sits between.
# Measured 2026-12-28 with the records' locks (B4c-2a; detrytus 2828e87),
# plain and with checks: 2,294 and 2,974, and with the lap 4,981 and 6,905.
# Measured 2026-12-28 with every write to a record asserting its lock in
# checked builds (#234, B4c-3; detrytus 2828e87), 2,318 and 5,247, and with
# the lap 5,005 and 9,178: a bound for each build, between its two.
STEPS_PER_IDLE_ROUSE = 7_200 if CHECKED else 3_900


@pytest.mark.parametrize("harts", [1], indirect=True)
def test_a_stopped_caller_costs_an_idle_receive_no_lap_of_the_table():
    # A server roused while only a stopped caller waits (the console
    # server's interrupts, every process's end) walks its calling slots,
    # finds every caller counted halted there, and sleeps: no lap.
    per_rouse = (idle_receive_steps(120, True) - idle_receive_steps(40, True)) / 80
    assert per_rouse < STEPS_PER_IDLE_ROUSE, per_rouse


# A server, program 2: it waits for init's word, takes one call, answers
# it 42 and exits with what receive gave, as TAKE_CALL's a0.
ONE_CALL_SERVER = f"""
        .gp   USER_GP
        li    a0, SYS_RECV
        sys
{TAKE_CALL}
        mv    s5, a0
{REPLY_42}
        mv    a1, s5
        {EXIT}
"""


@pytest.mark.parametrize(
    "fails",
    [0, pytest.param(1, marks=pytest.mark.skipif(not CHECKED, reason="a check"))],
)
def test_sigcont_wakes_a_server_asleep_with_only_a_stopped_caller(fails):
    # The server receives while its one caller is stopped: it sleeps in
    # receive (not ending, which would mean it took the call). SIGCONT
    # wakes it, and it takes the call. With ptry_fails, unpark's try of the
    # server's lock (the server, 1, is below the caller, 2) finds it held:
    # lock_peer gives the caller's, takes both lowest first and tests the
    # call again, and the count left at 0 shows the try was made.
    init = report(
        spawn(2, "s1"),
        spawn(1, "s2"),
        *queued_and_stopped("s2", "s1"),
        tell("s1", 1),
        until_state("s1", "ST_RECEIVE", "ST_ZOMBIE"),
        signal("SIGCONT", "s2"),
        f"{wait_for('s2')}\n        mv a0, a1",
        f"{wait_for('s1')}\n        mv a0, a1",
    )
    kernel = kernel_with("data.s", "ptry_fails: .word 0", f"ptry_fails: .word {fails}")
    image = build(init, QUEUED_CALLER, ONE_CALL_SERVER, kernel=str(kernel))
    result = run_image(image)
    assert said(result) == [
        *(1, 2, 0, L["ST_CALL"], L["KILL_STOPPED"], 0, L["ST_RECEIVE"]),
        *(L["KILL_CAUGHT"], 42, taken(2)),
    ], result.console
    (left,) = result.words([image.labels["ptry_fails"] + image.symbols["KOFF"]])
    assert left == 0


@pytest.mark.parametrize("harts", [1, 3, 6], indirect=True)
def test_a_server_asleep_in_receive_is_killed_there():
    # No caller will ever come, so only the kill wakes it, from receive's
    # sleep, which runs without K (design 7, C1). Init sees it in
    # ST_RECEIVE first, kills it, and waits for it.
    server = f"""
        .gp   USER_GP
        li    a0, SYS_RECEIVE
        sys
        li    a1, 5
        {EXIT}
"""
    init = report(
        spawn(1, "s1"),
        until_state("s1", "ST_RECEIVE"),
        signal("SIGKILL", "s1"),
        f"{wait_for('s1')}\n        mv a0, a1",
    )
    result = run_image(build(init, server))
    assert result.exit_code == 0, result.console  # no deadlock
    # It never got past receive (it would exit 5): a1 is the signal.
    assert said(result) == [1, L["ST_RECEIVE"], 0, L["SIGKILL"]], result.console


def test_a_stopped_callers_server_ending_fails_the_call_once():
    # The server ends while the caller is stopped with its call queued:
    # the call fails, E_NOPROC, which the caller sees once it goes on.
    server = f"""
        .gp   USER_GP
        li    a0, SYS_RECV
        sys
        li    a1, 0
        {EXIT}
"""
    init = report(
        spawn(2, "s1"),
        spawn(1, "s2"),
        *queued_and_stopped("s2", "s1"),
        tell("s1", 1),
        f"{wait_for('s1')}\n        mv a0, a1",
        signal("SIGCONT", "s2"),
        f"{wait_for('s2')}\n        mv a0, a1",
    )
    result = run(init, QUEUED_CALLER, server)
    assert said(result) == [
        *(1, 2, 0, L["ST_CALL"], L["KILL_STOPPED"], 0, 0),
        *(L["KILL_CAUGHT"], E_NOPROC),
    ], result.console


def test_a_stopped_caller_killed_leaves_no_call_behind():
    # SIGKILL ends the stopped caller: init's receive then gives its
    # alarm, no call from the dead slot, and the machine powers off.
    init = report(
        spawn(1, "s1"),
        *queued_and_stopped("s1"),
        signal("SIGKILL", "s1"),
        f"{wait_for('s1')}\n        mv a0, a1",
        ALARMED_RECEIVE,
    )
    result = run(init, QUEUED_CALLER)
    assert said(result) == [
        *(1, 0, L["ST_CALL"], L["KILL_STOPPED"], 0, L["SIGKILL"], ALARM),
    ], result.console
    assert "all processes exited" in result.console


def test_a_caught_signal_to_a_stopped_queued_caller_cuts_the_call_short():
    # The caller catches SIGUSR1, stopped with its call queued: the call
    # never reached init, so it ends E_INTR at once, and the caller parks.
    # After SIGCONT its handler runs and it calls again; init takes that
    # call once. The caller exits with the result * 1000 + c_hits * 100 +
    # the calls it made.
    caller = f"""
        .gp   USER_GP
        li    a0, SYS_SIGACTION
        li    a1, SIGUSR1
        li    a2, SIG_CATCH
        la    a3, c_h
        sys
        li    a0, SYS_RECV
        sys
        mv    s1, a1
        li    s2, 0                    # s2: calls made
1:      addi  s2, s2, 1
        li    a0, SYS_CALL
        mv    a1, s1
        li    a2, 7
        li    a3, 8
        li    a4, 9
        li    a5, 10
        sys
        li    t0, E_INTR
        beq   a0, t0, 1b
        li    t0, 1000
        mul   a1, a0, t0
        lw    t0, c_hits
        li    t1, 100
        mul   t0, t0, t1
        add   a1, a1, t0
        add   a1, a1, s2
        {EXIT}
c_h:    lw    t0, c_hits
        addi  t0, t0, 1
        sw    t0, c_hits
        li    a0, SYS_SIGRETURN
        sys
        .align 1
c_hits: .word 0
"""
    init = report(
        spawn(1, "s1"),
        *queued_and_stopped("s1"),
        signal("SIGUSR1", "s1"),
        ALARMED_RECEIVE,
        signal("SIGCONT", "s1"),
        TAKE_CALL,
        REPLY_42,
        ALARMED_RECEIVE,
        f"{wait_for('s1')}\n        mv a0, a1",
    )
    result = run(init, caller)
    assert said(result) == [
        *(1, 0, L["ST_CALL"], L["KILL_STOPPED"], L["KILL_CAUGHT"], ALARM),
        *(L["KILL_CAUGHT"], taken(1), 0, ALARM, 42 * 1000 + 100 + 2),
    ], result.console


def test_a_running_callers_queued_call_is_taken_with_its_note_set():
    # Two threads of one process each call init, which has not received;
    # a caught SIGUSR1 then cuts one call short (post wakes one thread),
    # and leaves the other queued with its signal note set, its process
    # running. receive asks a caller with its note set whether its process
    # is halted, rather than passing over it: init takes both calls, the
    # interrupted one made again. The client exits with c_hits * 100 + the
    # calls its threads made.
    client = f"""
        .gp   USER_GP
        li    a0, SYS_SIGACTION
        li    a1, SIGUSR1
        li    a2, SIG_CATCH
        la    a3, c_h
        sys
        li    a0, SYS_THREAD
        la    a1, c_call
        li    a2, V_USER - 3000
        li    a3, 0
        li    a4, 0
        sys
        mv    s3, a0                   # s3: the second thread
        li    a0, SYS_SEND             # init: the thread to watch
        li    a1, 0
        mv    a2, s3
        sys
        call  c_one
        li    a0, SYS_JOIN
        mv    a1, s3
        li    a2, JOIN_WAIT
        sys
        lw    t0, c_hits
        li    t1, 100
        mul   t0, t0, t1
        lw    a1, c_calls
        add   a1, a1, t0
        {EXIT}
c_call: call  c_one
        li    a0, SYS_TEXIT
        li    a1, 0
        sys
# c_one: call init until the call is not cut short, counting each.
c_one:  mv    s4, ra
1:      lw    t0, c_calls              # two threads: a slip costs one count
        addi  t0, t0, 1
        sw    t0, c_calls
        li    a0, SYS_CALL
        li    a1, 0
        li    a2, 7
        li    a3, 8
        li    a4, 9
        li    a5, 10
        sys
        li    t0, E_INTR
        beq   a0, t0, 1b
        mv    ra, s4
        ret
c_h:    lw    t0, c_hits
        addi  t0, t0, 1
        sw    t0, c_hits
        li    a0, SYS_SIGRETURN
        sys
        .align 1
c_hits: .word 0
c_calls: .word 0
"""
    init = report(
        spawn(1, "s1"),
        "li a0, SYS_RECV\n        sys\n        mv s2, a1\n        mv a0, zero",
        until_state("s2", "ST_CALL"),
        until_state("s1", "ST_CALL"),
        signal("SIGUSR1", "s1"),
        TAKE_CALL + "\n        li a0, 0",
        REPLY_42,
        TAKE_CALL + "\n        li a0, 0",
        REPLY_42,
        f"{wait_for('s1')}\n        mv a0, a1",
    )
    result = run(init, client)
    assert said(result) == [
        *(1, 0, L["ST_CALL"], L["ST_CALL"], L["KILL_CAUGHT"]),
        *(0, 0, 0, 0, 100 + 3),
    ], result.console


# A caller that calls init again whenever init has replied.
RECALLER = """
        li    a0, SYS_RECV
        sys
1:      li    a0, SYS_CALL
        li    a1, 0
        li    a2, 0
        sys
        j     1b
"""

# Receive a call, leaving notices aside, and print the caller; s6 keeps it.
NEXT_CALLER = """
7:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, 7b
        mv    s6, a0
        call  putn"""
ANSWER = """
        li    a0, SYS_REPLY
        mv    a1, s6
        li    a2, 0
        sys"""


def test_the_caller_taken_last_has_its_next_turn_last():
    # 1, answered, calls again before the next receive, which takes 2.
    result = run(
        f"""
        .gp   USER_GP
        {spawns(1, "s1", "s2")}
        {go("s1")}
        {calling("s1")}
        {go("s2")}
        {calling("s2")}
        {NEXT_CALLER}
        {ANSWER}
        {calling("s1", "s2")}
        {NEXT_CALLER}
        {ANSWER}
        {calling("s1", "s2")}
        {NEXT_CALLER}
{SERVER_DATA}
""",
        RECALLER,
    )
    assert said(result) == [1, 2, 1], result.console


def test_a_call_the_server_holds_is_not_received_again():
    # The server holds 2's call while 1, the last one taken, and 3 wait: a
    # walk from after 1 passes 2.
    result = run(
        f"""
        .gp   USER_GP
        {spawns(1, "s1", "s2", "s3")}
        {go("s2")}
        {calling("s2")}
        {NEXT_CALLER}
        {go("s1")}
        {calling("s1")}
        {NEXT_CALLER}
        {ANSWER}
        {go("s3")}
        {calling("s1", "s3")}
        {NEXT_CALLER}
        {NEXT_CALLER}
{SERVER_DATA}
""",
        RECALLER,
    )
    assert said(result) == [2, 1, 3, 1], result.console


# --- the order of notices ----------------------------------------------------------

# By init's word: 1 gets a descriptor for init's handle 5 and ends, which
# closes it; 2 notifies init and stays.
NOTICER = f"""
        li    a0, SYS_RECV
        sys
        li    t0, 2
        beq   a1, t0, 1f
        li    a0, SYS_CALL
        li    a1, 0
        li    a2, 0
        sys
        {exit_with("zero")}
1:      li    a0, SYS_NOTIFY
        li    a1, 0
        sys
        li    a0, SYS_RECV
        sys
"""


def test_receive_gives_the_notices_waiting_in_one_order():
    # One of each kind waits at once: a held caller's signal, the console's
    # interrupt, the alarm, a closed handle, a notification and an ending
    # come in that order, whatever came first: a fresh process's receive
    # takes its turns from the first (take_notice, PCB_NOTE_NEXT).
    result = run(
        f"""
        .gp   USER_GP
        {spawns(1, "s1", "s2")}
        {spawn(2, "s3")}
        {go("s3")}
        {calling("s3")}
        {NEXT_CALLER}                   # 3's call, held to the end
        {go("s1")}
        {calling("s1")}
        {NEXT_CALLER}
        li    a0, SYS_GIVE
        mv    a1, s1
        li    a2, 5
        sys
        {ANSWER}
        {wait_for("s1")}                # ended, 5 closed
        {tell("s2", 2)}
        {until_state("s2", "ST_RECV")}  # it has notified
        li    a0, SYS_ALARM
        li    a1, 0                     # long past
        li    a2, 0
        li    a3, ALARM_NOTICE
        sys
        li    a0, SYS_DRIVE
        li    a1, SRC_CONSOLE
        sys
        call  putn
        li    a0, SYS_ARM
        li    a1, SRC_CONSOLE
        sys
        call  putn
        csrr  a1, time                  # until both have come
        li    t0, 20000
        add   a1, a1, t0
        li    a0, SYS_SLEEP
        li    a2, 0
        sys
        {signal("SIGUSR1", "s3")}
        li    s8, 6
2:      li    a0, SYS_RECEIVE
        sys
        {printed("a0", "a1", "a2")}
        addi  s8, s8, -1
        bnez  s8, 2b
{SERVER_DATA}
""",
        NOTICER,
        CATCHER,
        input="x",
    )
    kernel = L["FROM_KERNEL"]
    assert said(result) == [
        *(3, 1, 0, 0),
        *(kernel, L["NOTE_INTR"], 3),
        *(kernel, L["NOTE_IRQ"], L["SRC_CONSOLE"]),
        *(kernel, L["NOTE_ALARM"], 0),
        *(kernel, L["NOTE_CLOSED"], 5),
        *(kernel, L["NOTE_SIGNAL"], 2),
        *(kernel, L["NOTE_ENDED"], 1),
    ], result.console


def test_the_last_process_and_the_last_handle_give_notices_too():
    # Slot NPROC - 1 is spawned last, gets handle NHANDLE - 1, notifies and
    # ends: each of the three walks reaches its last flag.
    last = L["NPROC"] - 1
    client = f"""
        li    a0, SYS_GETPID
        sys
        li    t0, NPROC - 1
        bne   a0, t0, 1f
        li    a0, SYS_CALL
        li    a1, 0
        li    a2, 0
        sys
        li    a0, SYS_CLOSE
        li    a1, 0
        sys
        li    a0, SYS_NOTIFY
        li    a1, 0
        sys
        li    a0, SYS_RECV
        sys
1:      {exit_with("zero")}
"""
    result = run(
        f"""
        .gp   USER_GP
1:      {spawn(1, "s1")}
        li    t0, NPROC - 1
        beq   s1, t0, 2f
        {wait_for("s1")}
        j     1b
2:      {calling("s1")}
3:      li    a0, SYS_RECEIVE           # past the others' endings
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, 3b
        li    a0, SYS_GIVE
        mv    a1, s1
        li    a2, NHANDLE - 1
        sys
        li    a0, SYS_REPLY
        mv    a1, s1
        sys
        {until_state("s1", "ST_RECV")}
        li    s8, 3
4:      li    a0, SYS_RECEIVE
        sys
        {printed("a1", "a2")}
        li    t0, 2
        bne   s8, t0, 5f
        {go("s1")}
        {wait_for("s1")}
5:      addi  s8, s8, -1
        bnez  s8, 4b
{SERVER_DATA}
""",
        client,
        max_steps=60_000_000,
    )
    assert said(result) == [
        *(L["NOTE_CLOSED"], L["NHANDLE"] - 1),
        *(L["NOTE_SIGNAL"], last),
        *(L["NOTE_ENDED"], last),
    ], result.console


# --- a thread's call ---------------------------------------------------------------

# Its second thread calls init; its first waits for that one.
THREAD_CALLER = f"""
        .gp   USER_GP
        li    a0, SYS_THREAD
        la    a1, tc_call
        li    a2, V_USER - 3000
        sys
        mv    a1, a0
        li    a0, SYS_JOIN
        li    a2, JOIN_WAIT
        sys
        {exit_with("a1")}
tc_call:
        li    a0, SYS_CALL
        li    a1, 0
        li    a2, 6
        sys
        mv    a1, a0
        li    a0, SYS_TEXIT
        sys
"""


def test_a_threads_call_names_the_thread_and_its_process():
    # ... and waits while the process is stopped: the thread's own record
    # does not say so.
    result = run(
        f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        addi  s2, s1, 1                 # the thread
        {calling("s2")}
        {signal("SIGSTOP", "s1")}
        {ALARMED_RECEIVE}
        call  putn
        {signal("SIGCONT", "s1")}
7:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, 7b
        {printed("a0", "a1", "a5")}
        li    a0, SYS_REPLY
        mv    a1, s5
        li    a2, 42
        sys
        {wait_for("s1")}
        mv    a0, a1
        call  putn
{SERVER_DATA}
""",
        THREAD_CALLER,
    )
    assert said(result) == [ALARM, 2, 6, 1, 42], result.console


def test_a_call_is_answered_only_once_received():
    # Waiting is not held: neither its answer nor a copy reaches the
    # caller before receive has taken the call, which then is whole.
    result = run(
        f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {go("s1")}
        {calling("s1")}
        li    a0, SYS_REPLY
        mv    a1, s1
        li    a2, 5
        sys
        call  putn
        li    a0, SYS_COPYIN
        mv    a1, s1
        li    a2, V_USER
        la    a3, pinfo
        li    a4, 1
        sys
        call  putn
        {NEXT_CALLER}
        {REPLY_42.replace("s4", "s6")}
        call  putn
        {wait_for("s1")}
        mv    a0, a1
        call  putn
{SERVER_DATA}
""",
        CALLER,
    )
    assert said(result) == [E_NOPROC, E_NOPROC, 1, 0, 42], result.console


def test_a_notification_names_the_thread_that_sent_it():
    notifier = f"""
        .gp   USER_GP
        li    a0, SYS_THREAD
        la    a1, tn_notify
        li    a2, V_USER - 3000
        sys
        mv    a1, a0
        li    a0, SYS_JOIN
        li    a2, JOIN_WAIT
        sys
        {exit_with("a1")}
tn_notify:
        li    a0, SYS_NOTIFY
        li    a1, 0
        sys
        li    a0, SYS_RECV              # its end would take the notice back
        sys
"""
    result = run(
        f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        li    a0, SYS_RECEIVE
        sys
        {printed("a1", "a2")}
        sub   a0, s6, s1
        call  putn
{SERVER_DATA}
""",
        notifier,
    )
    assert said(result) == [L["NOTE_SIGNAL"], 2, 1], result.console


def test_who_hears_that_a_process_ended():
    # 1 has never received when its sibling 2 ends, so its first receive
    # gives its alarm. init, their parent, has not either, but hears of the
    # end, and no longer of 2's notification.
    first = f"""
        .gp   USER_GP
        li    a0, SYS_RECV
        sys
        csrr  a1, time
        addi  a1, a1, 1000
        li    a0, SYS_ALARM
        li    a2, 0                    # the time's high word
        li    a3, ALARM_NOTICE
        sys
        li    a0, SYS_RECEIVE
        sys
        {EXIT}
"""
    second = f"""
        li    a0, SYS_NOTIFY
        li    a1, 0
        sys
        {exit_with("zero")}
"""
    result = run(
        f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {spawn(2, "s2")}
        {wait_for("s2")}
        li    a0, SYS_RECEIVE
        sys
        {printed("a1", "a2")}
        {go("s1")}
        {wait_for("s1")}
        mv    a0, a1
        call  putn
{SERVER_DATA}
""",
        first,
        second,
    )
    assert said(result) == [L["NOTE_ENDED"], 2, L["NOTE_ALARM"]], result.console


def test_a_handle_given_again_takes_back_the_notice_that_it_closed():
    # init gives 5 to process 1, which closes it and waits; before it
    # receives again it gives 5 to 2, whose call it holds: 5 is not closed.
    client = f"""
        li    a0, SYS_RECV
        sys
        li    a0, SYS_CALL
        li    a1, 0
        li    a2, 0
        sys
        li    a0, SYS_CLOSE
        li    a1, 0
        sys
        li    a0, SYS_RECV
        sys
        {exit_with("zero")}
"""
    give = "li a0, SYS_GIVE\n        mv a1, {}\n        li a2, 5\n        sys"
    result = run(
        f"""
        .gp   USER_GP
        {spawns(1, "s1", "s2")}
        {go("s2")}
        {calling("s2")}
        {NEXT_CALLER}
        {go("s1")}
        {calling("s1")}
        {NEXT_CALLER}
        {give.format("s1")}
        {ANSWER}
        {until_state("s1", "ST_RECV")}
        {give.format("s2")}
        call  putn
        {ALARMED_RECEIVE}
        call  putn
{SERVER_DATA}
""",
        client,
    )
    assert said(result) == [2, 1, 0, ALARM], result.console


def test_recv_gives_0_and_the_value_however_it_came():
    # Any word may be the value, E_INTR's too, so a0 alone tells. 1 sends
    # twice before init receives: the mailbox holds one. 2 sleeps in recv.
    twice = f"""
        li    a0, SYS_SEND
        li    a1, 0
        li    a2, E_INTR
        sys
        mv    s1, a0
        li    a0, SYS_SEND
        li    a1, 0
        li    a2, 6
        sys
        li    t0, 100
        mul   s1, s1, t0
        add   a1, s1, a0
        {EXIT}
"""
    asleep = f"""
        li    a0, SYS_RECV
        sys
        li    t0, 100
        mul   a0, a0, t0
        add   a1, a0, a1
        {EXIT}
"""
    receive = f"li a0, SYS_RECV\n        sys\n        {printed('a0', 'a1')}"
    result = run(
        f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {wait_for("s1")}
        mv    a0, a1
        call  putn
        {receive}
        li    a0, SYS_SEND              # empty again: to itself
        li    a1, 0
        li    a2, 8
        sys
        call  putn
        {receive}
        {spawn(2, "s2")}
        {until_state("s2", "ST_RECV")}
        li    a0, SYS_SEND
        mv    a1, s2
        li    a2, 7
        sys
        call  putn
        {wait_for("s2")}
        mv    a0, a1
        call  putn
{SERVER_DATA}
""",
        twice,
        asleep,
    )
    full = L["E_FULL"]
    assert said(result) == [full, 0, L["E_INTR"], 0, 0, 8, 0, 7], result.console


# init, holding a call (s6), reserves a descriptor for it: prints which.
RESERVE = """
        li    a0, SYS_RESERVE
        mv    a1, s6
        sys
        call  putn"""


def test_a_reply_frees_what_is_left_of_several_reservations():
    # Two are reserved and the first is filled: the other is free again for
    # the caller's next call.
    result = run(
        f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {go("s1")}
        {calling("s1")}
        {NEXT_CALLER}
        {RESERVE}
        {RESERVE}
        li    a0, SYS_FILL
        mv    a1, s6
        li    a2, 0
        li    a3, 5
        sys
        call  putn
        {ANSWER}
        {calling("s1")}
        {NEXT_CALLER}
        {RESERVE}
{SERVER_DATA}
""",
        RECALLER,
    )
    assert said(result) == [1, 0, 1, 0, 1, 1], result.console


def test_give_and_reserve_fill_a_table_to_its_last_descriptor():
    give = "li a0, SYS_GIVE\n        mv a1, s6\n        li a2, 5\n        sys"
    result = run(
        f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {go("s1")}
        {calling("s1")}
        {NEXT_CALLER}
        li    s7, NDESC - 1
2:      {give}
        addi  s7, s7, -1
        bnez  s7, 2b
        {RESERVE}                       # the last
        {RESERVE}
        {give}
        call  putn
{SERVER_DATA}
""",
        RECALLER,
    )
    full = L["E_MFILE"]
    assert said(result) == [1, L["NDESC"] - 1, full, full], result.console


# No process has these numbers: beside the table, and so far out that a
# record there would be no memory of the kernel's, or outside a word.
NOBODY = ("-1", "NPROC", "-NPROC", "100000", "-100000", "3812798742493")


@pytest.mark.parametrize("pid", NOBODY)
def test_a_number_outside_the_table_is_nobodys(pid):
    calls = [
        "SEND",
        "CALL",
        "NOTIFY",
        "REPLY",
        "PASS",
        "COPYIN",
        "COPYOUT",
        "GIVE",
        "RESERVE",
        "FILL",
    ]
    each = "".join(
        f"""
        li    a0, SYS_{name}
        li    a1, {pid}
        li    a2, 0
        li    a3, 0
        li    a4, 0
        sys
        call  putn"""
        for name in calls
    )
    # ... and as the server a held call is passed to.
    result = run(
        f"""
        .gp   USER_GP
{each}
        {spawn(1, "s1")}
        {go("s1")}
        {calling("s1")}
        {NEXT_CALLER}
        li    a0, SYS_PASS
        mv    a1, s6
        li    a2, {pid}
        sys
        call  putn
{SERVER_DATA}
""",
        RECALLER,
    )
    assert said(result) == [E_NOPROC] * len(calls) + [1, E_NOPROC], result.console


@pytest.mark.parametrize("fd", ("-1", "NDESC", "100000", "-100000", "3812798742493"))
def test_a_number_outside_the_descriptors_is_none(fd):
    calls = {"READ": "0", "WRITE": "0", "IOCALL": "IO_READ", "CLOSE": "0"}
    calls |= {"DUP2": "0", "FDFLAGS": "0"}
    each = "".join(
        f"""
        li    a0, SYS_{name}
        li    a1, {fd}
        li    a2, {a2}
        li    a3, 0
        sys
        call  putn"""
        for name, a2 in calls.items()
    )
    # ... and as the one fill names.
    result = run(
        f"""
        .gp   USER_GP
{each}
        {spawn(1, "s1")}
        {go("s1")}
        {calling("s1")}
        {NEXT_CALLER}
        li    a0, SYS_FILL
        mv    a1, s6
        li    a2, {fd}
        li    a3, 5
        sys
        call  putn
{SERVER_DATA}
""",
        RECALLER,
    )
    bad = L["E_BADF"]
    assert said(result) == [bad] * len(calls) + [1, bad], result.console


@pytest.mark.parametrize("call", ("COPYIN", "COPYOUT"))
def test_a_copy_across_pages_ends_where_it_should(call):
    # 9 trytes, 4 of them before a page boundary on each side: the tryte
    # after the last stays as it was on the side written. A page is the
    # addresses 9841 either side of its centre; these two are the stack's.
    fill = """
        li    t0, NEXT_PAGE - 4
        li    t1, 10
1:      st    s0, 0(t0)
        addi  t0, t0, 1
        addi  s0, s0, 1
        addi  t1, t1, -1
        bnez  t1, 1b"""
    show = "".join(
        f"""
        li    a0, NEXT_PAGE
        lt    a0, {i}(a0)
        call  putn"""
        for i in (-4, -1, 0, 4, 5)
    )
    held = f"""
        li    a0, SYS_{call}
        mv    a1, s6
        li    a2, NEXT_PAGE - 4
        li    a3, NEXT_PAGE - 4
        li    a4, 9
        sys
        call  putn"""
    result = run(
        f"""
        .gp   USER_GP
        .equ  NEXT_PAGE, V_USER - PAGE - 9841
        li    s0, 100
        {fill}
        {spawn(1, "s1")}
        {NEXT_CALLER}
        {held}
        {show}
        {ANSWER}
        {wait_for("s1")}
        mv    a0, a1
        call  putn
{SERVER_DATA}
""",
        f"""
        li    s0, 200
        {fill}
        li    a0, SYS_CALL
        li    a1, 0
        li    a2, 0
        sys
        li    t0, NEXT_PAGE
        lt    a1, 4(t0)
        lt    t0, 5(t0)
        li    t1, 1000
        mul   a1, a1, t1
        add   a1, a1, t0
        {EXIT}
""",
    )
    init, child = ([200, 203, 204, 208, 109], 208 * 1000 + 209)
    if call == "COPYOUT":
        init, child = ([100, 103, 104, 108, 109], 108 * 1000 + 209)
    assert said(result) == [1, 0, *init, child], result.console


def test_a_thread_that_ends_holding_a_call_fails_it():
    # init's second thread takes 2's call and ends; init goes on.
    result = run(
        f"""
        .gp   USER_GP
        li    a0, SYS_THREAD
        la    a1, t_hold
        li    a2, V_USER - 3000
        sys
        {spawn(1, "s1")}
        {wait_for("s1")}
        mv    a0, a1
        call  putn
        j     t_done
t_hold: li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, t_hold
        li    a0, SYS_TEXIT
        li    a1, 0
        sys
t_done:
{SERVER_DATA}
""",
        f"""
        li    a0, SYS_CALL
        li    a1, 1
        li    a2, 0
        sys
        mv    a1, a0
        {EXIT}
""",
    )
    assert said(result) == [E_NOPROC], result.console


def test_a_server_hears_of_a_handle_its_own_thread_closed():
    # init's second thread calls init, is given 5 in their shared table and
    # closes it: the thread is not init's record, so init gets the notice.
    result = run(
        f"""
        .gp   USER_GP
        li    a0, SYS_THREAD
        la    a1, th_close
        li    a2, V_USER - 3000
        sys
        {NEXT_CALLER}
        li    a0, SYS_GIVE
        mv    a1, s6
        li    a2, 5
        sys
        {ANSWER}
        {ALARMED_RECEIVE}
        call  putn
        li    a1, 0
        {EXIT}
th_close:
        li    a0, SYS_CALL
        li    a1, 0
        li    a2, 0
        sys
        li    a0, SYS_CLOSE
        li    a1, 0
        sys
        li    a0, SYS_RECV
        sys
{PUTN}
""",
    )
    assert said(result) == [1, -1000 + L["NOTE_CLOSED"]], result.console


# --- a call queued on a handle that closed ---------------------------------------


@pytest.mark.parametrize("stopped", [False, True])
def test_a_call_queued_on_a_closed_handle_never_reaches_the_server(stopped):
    # 1's threads 3 to 6 wait for init: 3 reads a descriptor of handle 2, 4
    # one of handle 6, 5's plain call has a 2 where the read has its handle,
    # and so has 6's, which process 2 passed on. 1 then closes handle 2's only
    # descriptor and calls. init hears of the close first and may give 2 out
    # again from then on, so 3's read may not follow it (#476): it is E_BADF,
    # 1's exit code. The rest are taken as ever. Stopped, 3 could be passed
    # over for any time.
    client = f"""
        .gp   USER_GP
        li    s1, 0
        {call("s1", 0)}
        {thread("c_closed")}
        mv    s2, a0
        {thread("c_open", stack="V_USER - 4000")}
        {thread("c_plain", stack="V_USER - 5000")}
        {thread("c_passed", stack="V_USER - 6000")}
        li    a0, SYS_RECV
        sys
        li    a0, SYS_CLOSE
        li    a1, 0
        sys
        {call("s1", 2, 9)}
        {join("s2")}
        {EXIT}
c_closed:
        li    a1, 0
        j     c_read
c_open: li    a1, 1
c_read: li    a0, SYS_READ
        li    a2, 0
        li    a3, 0
        sys
        j     c_end
c_plain:
        li    s1, 0
        {call("s1", 1, 2)}
        j     c_end
c_passed:
        li    s1, 2
        {call("s1", 0)}
c_end:  mv    a1, a0
        li    a0, SYS_TEXIT
        sys
"""
    passer = """
1:      li    a0, SYS_RECEIVE
        sys
        mv    a1, a0
        li    a0, SYS_PASS
        li    a2, 0                    # to init, which gets this one's number
        sys
        j     1b
"""
    give = "li a0, SYS_GIVE\n        mv a1, s1\n        li a2, {}\n        sys"
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {spawn(2, "s2")}
        {NEXT_CALLER}
        {give.format(2)}
        {give.format(6)}
        {ANSWER}
        li    s2, 3
        li    s3, 4
        li    s4, 5
        li    s5, 6
        {calling("s2", "s3", "s4", "s5")}
        {go("s1")}
        {calling("s1")}
        {signal("SIGSTOP", "s1") if stopped else ""}
        li    s2, 5                    # what it receives, endings aside
8:      li    a0, SYS_RECEIVE
        sys
        li    t0, NOTE_ENDED
        bne   a1, t0, 9f
        bltz  a0, 8b
9:      mv    s6, a0
        mv    s7, a2
        call  putn
        mv    a0, s7
        call  putn
        {ANSWER}
        {signal("SIGCONT", "s1")}
        addi  s2, s2, -1
        bnez  s2, 8b
        {wait_for("s1")}
        mv    a0, a1
        call  putn
{SERVER_DATA}
"""
    result = run(init, client, passer)
    assert said(result) == [
        *(1, -1, 2),
        *(4, 6),
        *(5, 2),
        *(6, 2),
        *(1, 9),
        E_BADF,
    ], result.console


@pytest.mark.parametrize("fails", [0, 1, 2, 3] if CHECKED else [0])
def test_every_call_queued_on_a_closed_handle_fails(fails):
    # init, below the server in the table, and its threads 2 and 3, above it,
    # read one descriptor, and its thread 4 closes it. The server tries for
    # init's lock at its first receive, at the notice and at init's last call;
    # as many tries as ptry_fails says find it held, and take both in order.
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {call("s1", 0)}
        {thread("i_read")}
        mv    s2, a0
        {thread("i_read", stack="V_USER - 4000")}
        mv    s3, a0
        {thread("i_close", stack="V_USER - 5000")}
        li    a0, SYS_READ
        li    a1, 0
        li    a2, 0
        li    a3, 0
        sys
        call  putn
        {join("s2")}
        mv    a0, a1
        call  putn
        {join("s3")}
        mv    a0, a1
        call  putn
        {call("s1", 0)}
        call  putn
        li    a1, 0
        {EXIT}
i_read: li    a0, SYS_READ
        li    a1, 0
        li    a2, 0
        li    a3, 0
        sys
        mv    a1, a0
        li    a0, SYS_TEXIT
        sys
i_close:
        li    s1, 1
        li    s2, 0
        li    s3, 2
        li    s4, 3
        {calling("s2", "s3", "s4")}
        li    a0, SYS_CLOSE
        li    a1, 0
        sys
        {go("s1")}
        li    a0, SYS_TEXIT
        li    a1, 0
        sys
{SERVER_DATA}
"""
    server = """
        .gp   USER_GP
        li    a0, SYS_RECEIVE
        sys
        mv    s1, a0
        li    a0, SYS_GIVE
        mv    a1, s1
        li    a2, 5
        sys
        li    a0, SYS_REPLY
        mv    a1, s1
        li    a2, 0
        sys
        li    a0, SYS_RECV
        sys
1:      li    a0, SYS_RECEIVE
        sys
        mv    a1, a0
        li    a0, SYS_REPLY            # a notice's is nobody's
        li    a2, 42
        sys
        j     1b
"""
    kernel = kernel_with("data.s", "ptry_fails: .word 0", f"ptry_fails: .word {fails}")
    image = build(init, server, kernel=str(kernel))
    result = run_image(image, max_steps=5_000_000)
    assert said(result) == [*3 * [E_BADF], 42], result.console
    if CHECKED:
        (left,) = result.words([image.labels["ptry_fails"] + image.symbols["KOFF"]])
        assert left == 0


def test_the_number_after_the_last_is_nobodys_once_slots_were_used():
    # After the table come the slots' epochs, how many tenants each has had:
    # read as a record, slot 29's is its state. 40 children, one after
    # another, take slots 1 to 40.
    result = run(
        f"""
        .gp   USER_GP
        li    s4, 40
2:      {spawn(1, "s1")}
        li    a0, SYS_WAIT
        sys
        addi  s4, s4, -1
        bnez  s4, 2b
        li    a0, SYS_SEND
        li    a1, NPROC
        li    a2, 5
        sys
        call  putn
        li    a1, 0
        {EXIT}
{SERVER_DATA}
""",
        f"""
        li    a1, 0
        {EXIT}
""",
    )
    assert said(result) == [E_NOPROC], result.console


def test_the_number_before_the_first_is_nobodys():
    # Before the table lies the last program's image, here full of 5s.
    full = f"""
        li    a1, 0
        {EXIT}
        .align 3
        .word {", ".join(["5"] * 3000)}
"""
    result = run(
        f"""
        .gp   USER_GP
        li    a0, SYS_SEND
        li    a1, -1
        li    a2, 5
        sys
        call  putn
        li    a0, SYS_NOTIFY
        li    a1, -1
        sys
        call  putn
        li    a1, 0
        {EXIT}
{PUTN}
""",
        full,
        full,
    )
    assert said(result) == [E_NOPROC] * 2, result.console


def test_a_descriptor_below_the_table_is_none_while_an_alarm_is_set():
    # The alarm's high word lies where descriptor -1 would have its server.
    calls = (("FDFLAGS", 0), ("DUP2", 0), ("IOCALL", "IO_READ"), ("CLOSE", 0))
    each = "".join(
        f"""
        li    a0, SYS_{name}
        li    a1, -1
        li    a2, {a2}
        li    a3, 0
        sys
        call  putn"""
        for name, a2 in calls
    )
    result = run(
        f"""
        .gp   USER_GP
        li    a1, 0
        li    a2, 1                    # the time's high word
        li    a3, ALARM_NOTICE
        li    a0, SYS_ALARM
        sys
        call  putn
{each}
        li    a1, 0                    # no alarm, so the machine ends
        li    a2, -1
        li    a3, ALARM_NOTICE
        li    a0, SYS_ALARM
        sys
        li    a1, 0
        {EXIT}
{PUTN}
"""
    )
    assert said(result) == [0] + [L["E_BADF"]] * len(calls), result.console


def test_an_ended_threads_alarm_does_not_signal_its_process():
    # init's thread asks for SIGALRM a little later and ends; init sleeps past
    # that time, and goes on.
    result = run(
        f"""
        .gp   USER_GP
        li    a0, SYS_THREAD
        la    a1, t_alarm
        li    a2, V_USER - 3000
        sys
        mv    a1, a0
        li    a2, JOIN_WAIT
        li    a0, SYS_JOIN
        sys
        mv    a0, a1
        call  putn                     # 0: its alarm was set
        csrr  a1, time
        li    t0, 1000000
        add   a1, a1, t0
        li    a2, 0                    # the time's high word
        li    a0, SYS_SLEEP
        sys
        call  putn
        li    a1, 0
        {EXIT}
t_alarm:
        csrr  a1, time
        li    t0, 300000
        add   a1, a1, t0
        li    a2, 0
        li    a3, ALARM_SIGNAL
        li    a0, SYS_ALARM
        sys
        mv    a1, a0
        li    a0, SYS_TEXIT
        sys
{PUTN}
"""
    )
    assert said(result) == [0, 0], result.console
    assert result.code_of(0) == 0


KTRAP_TABLE = (
    "        li    t0, PTBR_BOOT            # the kernel's own page table: the\n"
)
RETRY = "        lw    t0, PCB_RETRY(s0)        # its call runs again: a server woken\n"


@pytest.mark.parametrize(
    "old, new",
    [
        (KTRAP_TABLE, "        lw    t0, PCB_PTBR(sp)\n"),  # s0 is set below
        (RETRY, f"        lw    t0, PCB_PTBR(s0)\n        csrw  ptbr, t0\n{RETRY}"),
    ],
    ids=["trap", "retry"],
)
def test_a_system_call_on_a_process_page_table_panics(old, new):
    # Every call runs on the kernel's own table, PTBR_BOOT (kernel/syscall.s),
    # set on each trap and kept until resume returns, a retried call's too:
    # a kernel that leaves the caller's table live, at either, says so. A
    # server woken in receive is the retried call (ROUND_ROBIN): at one hart
    # it sleeps there before the first caller comes; at more it may not.
    image = build(ROUND_ROBIN, CALLER, kernel=str(kernel_with("trap.s", old, new)))
    result = run_image(image, harts=1)
    assert result.exit_code == 99, result.console
    assert "trylobite: panic, a system call ran on a process's page table\n" in (
        result.console
    ), result.console


# A long copy: more than COPY_UNLOCKED (tryst/kernel/ipc.tst), so it is made
# without the kernel lock, its client pinned.
LONG = 2187

# The server, process 1: it copies LONG trytes, each 1 but the last, 2, out to
# where its one caller names, prints what copyout said, replies and exits.
LONG_SERVER = f"""
        .gp   USER_GP
1:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, 1b
        mv    s1, a0
        mv    s2, a1
        la    t0, here
        li    t1, 1
        li    t2, {LONG - 1}
2:      st    t1, 0(t0)
        addi  t0, t0, 1
        addi  t2, t2, -1
        bnez  t2, 2b
        li    t1, 2
        st    t1, 0(t0)
        li    a0, SYS_COPYOUT
        mv    a1, s1
        la    a2, here
        mv    a3, s2
        li    a4, {LONG}
        sys
        call  sputn
        li    a0, SYS_REPLY
        mv    a1, s1
        li    a2, 0                    # the call's result
        sys
        li    a1, 0
        {EXIT}
{PUTN.replace("putn", "sputn").replace("digits", "sdigits")}
here:   .zero {LONG}
"""

# Its client, process 2: it calls with its buffer and exits with the sum of
# its trytes, or the call's error.
LONG_CLIENT = f"""
        .gp   USER_GP
        li    a0, SYS_CALL
        li    a1, 1
        la    a2, lbuf
        sys
        bnez  a0, 9f
        la    t0, lbuf
        li    t2, {LONG}
1:      lt    t1, 0(t0)
        add   a0, a0, t1
        addi  t0, t0, 1
        addi  t2, t2, -1
        bnez  t2, 1b
9:      {exit_with("a0")}
lbuf:   .zero {LONG}
"""


def test_a_long_copy_copies_every_tryte():
    # Without the kernel lock, as with it: every tryte of the client's
    # buffer is the server's, so they add up to LONG + 1.
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {spawn(2, "s2")}
        {wait_for("s2")}
        {exit_with("a1")}
"""
    result = run(init, LONG_SERVER, LONG_CLIENT)
    assert said(result) == [0], result.console
    assert result.code_of(2) == 1 + LONG, result.console


def test_a_long_copy_past_the_clients_memory_copies_nothing():
    # Checked whole under the lock first, as a short one: E_FAULT, and the
    # client's memory as it was.
    client = LONG_CLIENT.replace("la    a2, lbuf", "li    a2, V_USER + 9842 - 1000")
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {spawn(2, "s2")}
        {wait_for("s2")}
        {exit_with("a1")}
"""
    result = run(init, LONG_SERVER, client)
    assert said(result) == [E_FAULT], result.console


def test_a_long_copy_across_pages_on_both_sides_copies_every_tryte():
    # From the server's stack and to the client's, each across the bottom
    # of its own page into the one below, at different places: the copy goes
    # in three pieces, and the client's page below, untouched, comes as the
    # check reaches it.
    server = LONG_SERVER.replace(
        "        la    t0, here\n", "        li    t0, V_USER - 9842 - 1500\n"
    ).replace("        la    a2, here\n", "        li    a2, V_USER - 9842 - 1500\n")
    client = LONG_CLIENT.replace("la    a2, lbuf", "li    a2, V_USER - 9842 - 1000")
    client = client.replace("la    t0, lbuf", "li    t0, V_USER - 9842 - 1000")
    assert "here\n" not in server.split("here:")[0] and "lbuf\n" not in client
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {spawn(2, "s2")}
        {wait_for("s2")}
        {exit_with("a1")}
"""
    result = run(init, server, client)
    assert said(result) == [0], result.console
    assert result.code_of(2) == 1 + LONG, result.console


def test_a_failed_long_copy_leaves_the_clients_memory_as_it_was():
    # The 1,000 trytes the copy would reach in the client's page, before it
    # runs past it, stay 0: nothing is copied until both ranges are whole.
    client = LONG_CLIENT.replace("la    a2, lbuf", "li    a2, V_USER + 9842 - 1000")
    client = client.replace("la    t0, lbuf", "li    t0, V_USER + 9842 - 1000")
    client = client.replace(f"li    t2, {LONG}", "li    t2, 1000")
    assert "lbuf\n" not in client.split("lbuf:")[0]
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {spawn(2, "s2")}
        {wait_for("s2")}
        {exit_with("a1")}
"""
    result = run(init, LONG_SERVER, client)
    assert said(result) == [E_FAULT], result.console
    assert result.code_of(2) == 0, result.console


# kernel/data.s: how long the copy's window lasts with the lock given.
COPY_HOLD = "copy_hold: .word 0"


def test_a_client_killed_while_its_server_copies_ends_after_the_copy():
    # At three harts, the copy spinning in its window (copy_hold): init waits
    # for the client to be held (ST_REPLY), lets the server reach its copy,
    # and kills it. The kill comes back at once; the client, pinned, stays
    # ST_REPLY while the copy goes on into its pages (thread::end leaves it),
    # and ends, killed, once the copy has unpinned it: the server keeps the
    # call and sleeps, so only the unpin can let it go. The server prints
    # copyout's result and the clock either side of it; init, the kill's
    # result, the clock and the client's state just after it, and, once it
    # has ended the server too, how the client ended.
    server = (
        LONG_SERVER.replace(
            """        li    a0, SYS_COPYOUT
        mv    a1, s1""",
            """        csrr  s4, time
        li    a0, SYS_COPYOUT
        mv    a1, s1""",
        )
        .replace(
            """        sys
        call  sputn
""",
            """        sys
        csrr  s5, time
        call  sputn
        mv    a0, s4
        call  sputn
        mv    a0, s5
        call  sputn
""",
        )
        .replace(
            """        li    a0, SYS_REPLY
        mv    a1, s1
        li    a2, 0                    # the call's result
        sys
""",
            """        li    a0, SYS_SEND             # it has printed
        li    a1, 0
        li    a2, 1
        sys
8:      li    a0, SYS_RECEIVE          # it keeps the call
        sys
        j     8b
""",
        )
    )
    assert server.count("csrr") == 2 and "SYS_REPLY" not in server
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {spawn(2, "s2")}
6:      li    a0, SYS_YIELD
        sys
        li    a0, SYS_PROC
        mv    a1, s2
        la    a2, pinfo
        sys
        la    t0, pinfo
        lw    t0, PI_STATE(t0)
        li    t1, ST_REPLY
        bne   t0, t1, 6b
        li    t0, 20000                # the server's way to its copy
7:      addi  t0, t0, -1
        bnez  t0, 7b
        li    a0, SYS_KILL
        mv    a1, s2
        li    a2, FOR_SELF
        li    a3, SIGKILL
        sys
        call  putn
        csrr  a0, time
        call  putn
        li    a0, SYS_PROC
        mv    a1, s2
        la    a2, pinfo
        sys
        la    t0, pinfo
        lw    a0, PI_STATE(t0)
        call  putn
        {wait_for("s2")}
        mv    s3, a0
        li    a0, SYS_RECV             # the server has printed
        sys
        li    a0, SYS_KILL
        mv    a1, s1
        li    a2, FOR_SELF
        li    a3, SIGKILL
        sys
        {wait_for("s1")}
        mv    a0, s3
        call  putn
        li    a1, 0
        {EXIT}
{PUTN}
        .align 1
pinfo:  .words PROCINFO / 3
"""
    kernel = kernel_with("data.s", COPY_HOLD, "copy_hold: .word 2000000")
    image = build(init, server, LONG_CLIENT, kernel=str(kernel))
    result = run_image(image, harts=3, max_steps=80_000_000)
    k = image.symbols
    kill, now, state, copied, before, after, how = said(result)
    assert before < now < after, result.console  # the kill came in the window
    assert (kill, state, copied, how) == (0, k["ST_REPLY"], 0, k["WAIT_KILLED"])


# kernel/data.s: how long give waits, in ticks, once it has let its client go.
GIVE_HOLD = "give_hold: .word 0"
GIVE_HELD = 8_000_000  # ticks: the slot is taken some 2,600,000 in

# Tell init the number in a0, again until its mailbox takes it.
TELL_INIT = """
        mv    s0, a0
1:      li    a0, SYS_SEND
        li    a1, 0
        mv    a2, s0
        sys
        beqz  a0, 2f
        li    a0, SYS_YIELD
        sys
        j     1b
2:"""

# The server of the test below, process 1: a long server whose copy into its
# one client pins the client's thread, and a second thread, the claimer,
# which tells init its number. Told a thread's number, the claimer starts and
# joins threads until one takes that thread's slot, and tells init when (the
# clock), or -1 if none did in twice the table's slots. Told again, it counts
# its process's open descriptors, by closing each, and tells init how many.
PINNING_SERVER = (
    LONG_SERVER.replace(
        "        .gp   USER_GP\n",
        f"""        .gp   USER_GP
        {thread("claimer")}
""",
    ).replace(
        f"""        call  sputn
        li    a0, SYS_REPLY
        mv    a1, s1
        li    a2, 0                    # the call's result
        sys
        li    a1, 0
        {EXIT}
""",
        """8:      li    a0, SYS_RECEIVE          # it keeps the call, quietly
        sys
        j     8b
""",
    )
    + f"""
claimer:
        li    a0, SYS_GETTID
        sys
        {TELL_INIT}
        li    a0, SYS_RECV             # a1: the thread whose slot to take
        sys
        mv    s1, a1
        li    s3, 2 * NPROC
3:      {thread("stub", stack="V_USER - 6000")}
        mv    s2, a0
        {join("s2")}
        beq   s2, s1, 4f
        addi  s3, s3, -1
        bnez  s3, 3b
        li    a0, -1
        j     5f
4:      csrr  a0, time
5:      {TELL_INIT}
        li    a0, SYS_RECV             # count them
        sys
        li    s1, 0
        li    s2, 0
6:      li    a0, SYS_CLOSE
        mv    a1, s1
        sys
        bnez  a0, 7f
        addi  s2, s2, 1
7:      addi  s1, s1, 1
        li    t0, NDESC
        blt   s1, t0, 6b
        mv    a0, s2
        {TELL_INIT}
9:      li    a0, SYS_RECV
        sys
        j     9b
stub:   li    a1, 0
        li    a0, SYS_TEXIT
        sys
"""
)
assert PINNING_SERVER.count("claimer:") == 1 and "SYS_REPLY" not in PINNING_SERVER

# Its client, process 2: a thread that calls the server with a long buffer,
# whose number it tells init, one that calls init, and its first thread,
# which ends the process when init says.
PINNED_CLIENT = f"""
        .gp   USER_GP
        {thread("pinned")}
        {TELL_INIT}
        {thread("caller", stack="V_USER - 6000")}
        li    a0, SYS_RECV
        sys
        li    a1, 7
        {EXIT}
pinned: li    a0, SYS_CALL
        li    a1, 1
        la    a2, lbuf
        sys
1:      j     1b
caller: li    a0, SYS_CALL
        li    a1, 0
        li    a2, 0
        sys
2:      j     2b
lbuf:   .zero {LONG}
"""


@pytest.mark.parametrize("harts", [3, 4])
def test_a_handle_given_as_its_client_ends_goes_to_the_clients_process(harts):
    # give (C4c1) lets its client thread's lock go before it finds the
    # descriptor, holding the client process's D. In that window
    # (give_hold) the client's process ends, the client thread goes, and
    # its slot, free at once as its process is ending, is taken by a
    # thread of another process, the server's; the process itself stays,
    # unburied, while a thread of it is pinned in the server's long copy.
    # The handle must go to the client's process, which the D holds, and
    # not to the slot's new tenant: the server's own table stays empty.
    # init prints the client thread, give's result, when the slot was
    # taken and when give returned (the precondition: in the window), how
    # the client ended, and the server's open descriptors.
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        li    a0, SYS_RECV             # the claimer
        sys
        mv    s5, a1
        {spawn(2, "s2")}
        li    a0, SYS_RECV             # the pinned thread
        sys
        mv    s4, a1
        {until_state("s4", "ST_REPLY")}
        li    t0, 20000                # the server's way to its copy
7:      addi  t0, t0, -1
        bnez  t0, 7b
        {NEXT_CALLER}
        li    a0, SYS_SEND             # the client's process ends
        mv    a1, s2
        li    a2, 1
        sys
        li    a0, SYS_SEND             # the claimer takes the slot
        mv    a1, s5
        mv    a2, s6
        sys
        li    a0, SYS_GIVE
        mv    a1, s6
        li    a2, 5
        sys
        csrr  s8, time
        call  putn
        li    a0, SYS_RECV
        sys
        mv    a0, a1
        call  putn
        mv    a0, s8
        call  putn
        {wait_for("s2")}
        call  putn
        li    a0, SYS_SEND
        mv    a1, s5
        li    a2, 1
        sys
        li    a0, SYS_RECV
        sys
        mv    a0, a1
        call  putn
        {signal("SIGKILL", "s1")}
        {wait_for("s1")}
        li    a1, 0
        {EXIT}
{SERVER_DATA}
"""
    kernel = kernel_with("data.s", COPY_HOLD, "copy_hold: .word 8000000")
    work = kernel.parent / "data.s"
    text = work.read_text()
    assert text.count(GIVE_HOLD) == 1
    work.write_text(text.replace(GIVE_HOLD, f"give_hold: .word {GIVE_HELD}"))
    image = build(init, PINNING_SERVER, PINNED_CLIENT, kernel=str(kernel))
    result = run_image(image, harts=harts, max_steps=900_000_000)
    assert result.exit_code == 0, result.console[-400:]
    k = image.symbols
    _, fd, taken, given, how, open_ = said(result)
    assert 0 <= taken < given, result.console  # precondition: in the window
    assert fd >= 0 and how == k["WAIT_EXITED"], result.console
    assert open_ == 0, result.console


# The copy matrix's fates (design 8.2) at its largest size: a copy over more
# than two pages, every fate of the client crossed with the server's, at 6
# harts, the copy held in its window (copy_hold). The rest of the matrix,
# pairwise over direction, size and page shape, is #461.
FATE_COPY = 2 * 19683 + 2187  # PAGE (include/layout.s) twice, and LONG
# Where each side's buffer is, on its stack below its own page: a program is
# one page, and the copy's check grows the client's stack to reach it.
FATE_AT = f"V_USER - 9842 - {FATE_COPY + 500}"


# The client, process 2: with a sibling fate, a thread of it waits for the
# first to be held (ST_REPLY), lets the server reach its copy, prints the
# clock, and exits the process with 9 ("exits") or grows its heap two pages
# and ends alone ("grows"). The first calls with its buffer and exits with
# the sum of its trytes plus 1,000,000 times the call's result: a whole sum
# with an error says the copy went in before the server ended.
def fate_client(fate: str) -> str:
    act = {
        "exits": f"""li    a1, 9
        {EXIT}""",
        "grows": """li    a0, SYS_BRK
        li    a1, BRK_QUERY
        sys
        li    t0, 2 * PAGE
        add   a1, a0, t0
        li    a0, SYS_BRK
        sys
        li    a0, SYS_TEXIT
        li    a1, 0
        sys""",
    }
    sibling = ""
    if fate in act:
        sibling = f"""
sib:    li    a0, SYS_GETPID
        sys
        mv    s1, a0
6:      li    a0, SYS_YIELD
        sys
        li    a0, SYS_PROC
        mv    a1, s1
        la    a2, cinfo
        sys
        la    t0, cinfo
        lw    t0, PI_STATE(t0)
        li    t1, ST_REPLY
        bne   t0, t1, 6b
        li    t0, 20000                # the server's way to its copy
7:      addi  t0, t0, -1
        bnez  t0, 7b
        csrr  a0, time
        call  cputn
        {act[fate]}
{PUTN.replace("putn", "cputn").replace("digits", "cdigits")}
        .align 1
cinfo:  .words PROCINFO / 3"""
    return f"""
        .gp   USER_GP
        {thread("sib") if sibling else ""}
        li    a0, SYS_CALL
        li    a1, 1
        li    a2, {FATE_AT}
        sys
        mv    s3, a0
        li    a0, 0
        li    t0, {FATE_AT}
        li    t2, {FATE_COPY}
1:      lt    t1, 0(t0)
        add   a0, a0, t1
        addi  t0, t0, 1
        addi  t2, t2, -1
        bnez  t2, 1b
        li    t0, 1000000
        mul   t0, s3, t0
        add   a0, a0, t0
        {exit_with("a0")}
{sibling}
"""


def ended(register: str) -> str:
    """Wait for it and print 1000 * how it ended + its code."""
    return f"""{wait_for(register)}
        li    t0, 1000
        mul   a0, a0, t0
        add   a0, a0, a1
        call  putn"""


def kill_now(register: str) -> str:
    return f"""li    a0, SYS_KILL
        mv    a1, {register}
        li    a2, FOR_SELF
        li    a3, SIGKILL
        sys"""


@pytest.mark.parametrize("harts", [6], indirect=True)
@pytest.mark.parametrize("server_fate", ["none", "killed"])
@pytest.mark.parametrize("client_fate", ["none", "killed", "exits", "grows"])
def test_a_long_copy_meets_each_fate_of_client_and_server(client_fate, server_fate):
    # The server fills its buffer first, so that taking the call leads
    # straight to the copy, as it does in LONG_SERVER.
    fill_at = LONG_SERVER.index("        la    t0, here\n")
    fill_end = LONG_SERVER.index("        li    a0, SYS_COPYOUT\n")
    take_at = LONG_SERVER.index("1:      li    a0, SYS_RECEIVE")
    moved = (
        LONG_SERVER[:take_at]
        + LONG_SERVER[fill_at:fill_end]
        + LONG_SERVER[take_at:fill_at]
        + LONG_SERVER[fill_end:]
    )
    server = (
        moved.replace(f"li    t2, {LONG - 1}", f"li    t2, {FATE_COPY - 1}")
        .replace(f"li    a4, {LONG}", f"li    a4, {FATE_COPY}")
        .replace("        la    t0, here\n", f"        li    t0, {FATE_AT}\n")
        .replace("        la    a2, here\n", f"        li    a2, {FATE_AT}\n")
        .replace(
            "        li    a0, SYS_COPYOUT\n",
            "        csrr  s4, time\n        li    a0, SYS_COPYOUT\n",
        )
        .replace(
            "        sys\n        call  sputn\n",
            "        sys\n        csrr  s5, time\n        call  sputn\n"
            "        mv    a0, s4\n        call  sputn\n        mv    a0, s5\n"
            "        call  sputn\n",
        )
    )
    assert server.count("csrr") == 2 and "la    t0, here" not in server
    assert f"li    a4, {FATE_COPY}" in server and "la    a2, here" not in server
    acts = []
    if client_fate == "killed":
        acts.append(kill_now("s2"))
    if server_fate == "killed":
        acts.append(kill_now("s1"))
    act = ""
    if acts:
        act = """li    t0, 20000                # the server's way to its copy
7:      addi  t0, t0, -1
        bnez  t0, 7b
        csrr  a0, time
        call  putn
        """ + "\n        ".join(acts)
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {spawn(2, "s2")}
6:      li    a0, SYS_YIELD
        sys
        li    a0, SYS_PROC
        mv    a1, s2
        la    a2, pinfo
        sys
        la    t0, pinfo
        lw    t0, PI_STATE(t0)
        li    t1, ST_REPLY
        bne   t0, t1, 6b
        {act}
        {ended("s2")}
        {ended("s1")}
        li    a1, 0
        {EXIT}
{PUTN}
        .align 1
pinfo:  .words PROCINFO / 3
"""
    kernel = kernel_with("data.s", COPY_HOLD, "copy_hold: .word 2000000")
    image = build(init, server, fate_client(client_fate), kernel=str(kernel))
    result = run_image(image, harts=6, max_steps=300_000_000)
    assert result.exit_code == 0, result.console  # no panic, no deadlock
    # Init prints the moment it acts, the sibling the moment it does; the
    # server, alive, its copy's result and the clock either side; init, how
    # the client ended and then the server. The client's end may come anywhere
    # among the server's three, each a call of its own (without K, init's wait
    # runs beside them): the copy's result, 0, is the server's first.
    out = said(result)
    actors = bool(acts) + (client_fate in ("exits", "grows"))  # init prints once
    nows, middle, server_end = out[:actors], out[actors:-1], out[-1]
    whole = FATE_COPY + 1  # every tryte 1 but the last, 2
    lost = -2 * 1_000_000 + whole  # E_NOPROC, yet every tryte went in
    client_end = {
        "none": lost if server_fate == "killed" else whole,
        "killed": 1000 * L["WAIT_KILLED"] + L["SIGKILL"],
        "exits": 9,
        "grows": lost if server_fate == "killed" else whole,
    }[client_fate]
    if server_fate == "killed":
        assert server_end == 1000 * L["WAIT_KILLED"] + L["SIGKILL"], out
        assert middle == [client_end], out
    else:
        assert server_end == 0, out
        assert client_end in middle and len(middle) == 4, out
        copy = list(middle)
        copy.remove(client_end)  # the server's three, in their order
        copied, before, after = copy
        assert copied == 0, out
        # Every act came while the bytes went, inside the window.
        assert all(before < t < after for t in nows), out


# --- calls without the kernel lock (#234, C1) ---------------------------------

# kernel/data.s: how long start_call's window lasts, the caller in ST_CALL and
# its server not yet rung.
CALL_HOLD = "call_hold: .word 0"


@pytest.mark.parametrize("harts", [2], indirect=True)
def test_a_hart_held_in_a_call_is_not_taken_for_asleep():
    # Two harts. The caller (process 2) calls ADDER on one and is held in
    # start_call's window (call_hold): it has entered ST_CALL, so it looks
    # asleep, while its hart runs the call without K. Init, on the other hart,
    # then waits for a message nobody sends, and its hart finds nothing to run:
    # every thread looks asleep, yet the call goes on. That hart must not say
    # deadlock (design 5.4, the idle-list rule): the caller ends once the call
    # is answered, and the deadlock, real by then, comes after. Init prints
    # the clock as it waits, the caller the clock either side of its call and
    # the call's result.
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {spawn(2, "s2")}
1:      csrr  t0, time
        li    t1, 302000
        blt   t0, t1, 1b
        csrr  a0, time
        call  putn
        li    a0, SYS_RECV
        sys
{PUTN}
"""
    caller = f"""
        .gp   USER_GP
1:      csrr  t0, time
        li    t1, 300000
        blt   t0, t1, 1b
        li    s1, 1
        csrr  s4, time
        {call("s1", 1, 2, 3, 4)}
        mv    s3, a1                   # w1 + w2
        csrr  s5, time
        mv    a0, s4
        call  sputn
        mv    a0, s5
        call  sputn
        mv    a0, s3
        call  sputn
        li    a1, 0
        {EXIT}
{PUTN.replace("putn", "sputn").replace("digits", "sdigits")}
"""
    kernel = kernel_with("data.s", CALL_HOLD, "call_hold: .word 200000")
    image = build(init, ADDER, caller, kernel=str(kernel))
    result = run_image(image, harts=2, max_steps=6_000_000)
    waited, before, after, sum_ = said(result)
    # Init waited while the call was held, well after it began to wait: the
    # call ends some 600000 after init's print held, 215 after it unheld
    # (5738 with checks; MEASURED 2026-12-29), so init's hart has looked
    # for work, and found none, inside the window.
    assert before < waited and after - waited > 300_000, result.console
    assert sum_ == 1 + 2, result.console
    assert result.code_of(2) == 0, result.console
    out = result.console
    assert "deadlock" in out, out[-300:]  # real, once the caller has gone
    assert out.index("process 2 exited") < out.index("deadlock"), out[-300:]


# How many calls each client of ping-pong makes.
PINGS = 200


def ping_pong(servers: int) -> str:
    """Init for ping-pong: `servers` servers (ADDER, program 1) and two
    clients (program 2) for each, told their server by init's word, then
    the sum of how the clients ended."""
    serving = [f"s{i}" for i in range(1, servers + 1)]
    clients = [f"s{i}" for i in range(servers + 1, 3 * servers + 1)]
    tell = "".join(
        f"\n        li a0, SYS_SEND\n        mv a1, {c}\n"
        f"        mv a2, {serving[k % servers]}\n        sys"
        for k, c in enumerate(clients)
    )
    waits = "".join(
        f"\n        {wait_for(c)}\n        add   s8, s8, a1" for c in clients
    )
    return f"""
        .gp   USER_GP
        {spawns(1, *serving)}
        {spawns(2, *clients)}{tell}
        li    s8, 0{waits}
        mv    a1, s8
        {EXIT}
"""


# A client of ping-pong: PINGS calls to the server init names, each with
# the count left, and ends with the sum of the replies' w1 + w2. Before
# each call it spins 0 to 40 rounds, one more each time: harts step in
# lockstep, so a fixed gap would land each call at the same point of its
# server's way to sleep, and a window there would be hit always or never.
PING = f"""
        .gp   USER_GP
        li    a0, SYS_RECV             # a1: its server
        sys
        mv    s1, a1
        li    s3, {PINGS}
        li    s4, 0
        li    s5, 0
1:      mv    t0, s5
2:      addi  t0, t0, -1
        bgez  t0, 2b
        addi  s5, s5, 1
        li    t0, 40
        blt   s5, t0, 3f
        li    s5, 0
3:      {call("s1", "s3", 1, 1, 1)}
        add   s4, s4, a1
        addi  s3, s3, -1
        bnez  s3, 1b
        {exit_with("s4")}
"""


@pytest.mark.parametrize("harts", [1, 3, 6], indirect=True)
def test_ping_pong_runs_to_its_count_with_no_wake_up_lost():
    # Call and receive test and sleep under one P each (design 5.1), with
    # no K: two servers, two clients each calling its server PINGS times,
    # so at 3 and 6 harts one client's call lands while its server goes to
    # sleep, on another hart, from answering the other's, and a lost wake-up
    # stalls them until max_steps. Each reply's w1 + w2 is the count
    # left + 1.
    result = run(ping_pong(2), ADDER, PING, max_steps=60_000_000)
    each = sum(k + 1 for k in range(1, PINGS + 1))
    assert result.code_of(0) == 4 * each, result.console[-300:]


def send(to: str, value: str) -> str:
    """send(to, value), again while the mailbox is full (E_FULL)."""
    return f"""
9:      li    a0, SYS_SEND
        mv    a1, {to}
        mv    a2, {value}
        sys
        bnez  a0, 9b"""


# A side of send ping-pong: told its partner and whether it starts (init's
# two sends), it sends PINGS down to 1 and takes as many, the starter
# sending first, and ends with the sum of what it took. Each send waits for
# the one before it to be taken, so the mailbox is never full but at start.
# The same spread of 0 to 40 rounds before each as PING.
PONG = f"""
        .gp   USER_GP
        li    a0, SYS_RECV
        sys
        mv    s1, a1                   # its partner
        li    a0, SYS_RECV
        sys
        mv    s2, a1                   # 1 if it starts
        li    s3, {PINGS}
        li    s4, 0
        li    s5, 0
1:      mv    t0, s5
2:      addi  t0, t0, -1
        bgez  t0, 2b
        addi  s5, s5, 1
        li    t0, 40
        blt   s5, t0, 3f
        li    s5, 0
3:      beqz  s2, 4f
        {send("s1", "s3")}
4:      li    a0, SYS_RECV
        sys
        add   s4, s4, a1
        bnez  s2, 5f
        {send("s1", "s3")}
5:      addi  s3, s3, -1
        bnez  s3, 1b
        {exit_with("s4")}
"""


@pytest.mark.parametrize("harts", [1, 3, 6], indirect=True)
def test_send_ping_pong_runs_to_its_count_with_no_wake_up_lost():
    # send and recv test and sleep under the receiver's P (design 5.1), with
    # no K (C3): two pairs, each side sending PINGS times, so at 3 and 6
    # harts a send lands while its receiver goes to sleep on another hart,
    # and a lost wake-up stalls the pair until max_steps. The side that
    # waits first is told first: a starter told first could send its first
    # ping before init's two words reached its partner.
    tells = "".join(
        f"""{send(b, a)}
        li    s6, 0
        {send(b, "s6")}
        {send(a, b)}
        li    s6, 1
        {send(a, "s6")}"""
        for a, b in (("s1", "s2"), ("s3", "s4"))
    )
    init = f"""
        .gp   USER_GP
        {spawns(1, "s1", "s2", "s3", "s4")}
        {tells}
        li    s8, 0
        {wait_for("s1")}
        add   s8, s8, a1
        {wait_for("s2")}
        add   s8, s8, a1
        {wait_for("s3")}
        add   s8, s8, a1
        {wait_for("s4")}
        add   s8, s8, a1
        mv    a1, s8
        {EXIT}
"""
    result = run(init, PONG, max_steps=60_000_000)
    each = sum(range(1, PINGS + 1))
    assert result.code_of(0) == 4 * each, result.console[-300:]


@pytest.mark.parametrize("harts", [2], indirect=True)
@pytest.mark.parametrize("victim", ["caller", "server"])
def test_a_kill_racing_a_call_held_in_its_window(victim):
    # The caller (process 2) calls ADDER (process 1) on one hart and is held
    # in start_call's window (call_hold), holding both their locks, its call
    # half made. Init, on the other hart, kills one of them meanwhile: the
    # kill waits for the lock the call holds, and lands after it, so the
    # caller is either killed with its call queued, never to be received
    # (init then calls ADDER itself, which answers), or the server is buried
    # with the call queued, which fails it once (E_NOPROC). Init prints the
    # clock either side of the kill, how the victim ended, and then the
    # caller's result or the code of its own call.
    target = "s2" if victim == "caller" else "s1"
    after = (
        f"""{call("s1", 1, 2, 3, 4)}
        mv    a0, a1                   # w1 + w2
        call  putn"""
        if victim == "caller"
        else f"""{wait_for("s2")}
        mv    a0, a1                   # the caller's exit code
        call  putn"""
    )
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {spawn(2, "s2")}
1:      csrr  t0, time
        li    t1, 302000
        blt   t0, t1, 1b
        csrr  s3, time
        li    a0, SYS_KILL
        mv    a1, {target}
        li    a2, FOR_SELF
        li    a3, SIGKILL
        sys
        csrr  s4, time
        mv    a0, s3
        call  putn
        mv    a0, s4
        call  putn
        {wait_for(target)}
        call  putn                     # a0: how it ended
        {after}
        li    a1, 0
        {EXIT}
{PUTN}
"""
    caller = f"""
        .gp   USER_GP
1:      csrr  t0, time
        li    t1, 300000
        blt   t0, t1, 1b
        li    s1, 1
        {call("s1", 1, 2, 3, 4)}
        {exit_with("a0")}
"""
    kernel = kernel_with("data.s", CALL_HOLD, "call_hold: .word 200000")
    image = build(init, ADDER, caller, kernel=str(kernel))
    result = run_image(image, harts=2, max_steps=8_000_000)
    k = image.symbols
    sent, back, how, last = said(result)
    # The kill came while the call was held, and waited for its lock: the
    # hold lasts some 600000 (MEASURED 2026-12-29, plain and checked).
    assert back - sent > 300_000, result.console
    assert how == k["WAIT_KILLED"], result.console
    assert last == (1 + 2 if victim == "caller" else E_NOPROC), result.console


# kernel/data.s: how long receive's window lasts, the caller chosen by the
# walk and its lock not yet taken. lock::hold counts turns of a loop of three
# steps, so the window is some three times as many steps.
TAKE_HOLD = "take_hold: .word 0"
TAKE_HELD = 200_000
TAKE_AT = 300_000  # when init receives
CONT_AT = TAKE_AT + 4 * TAKE_HELD  # when s1 goes on, past the window


@pytest.mark.parametrize("harts", [2], indirect=True)
def test_a_caller_stopped_after_receive_chose_it_is_not_taken():
    # Two harts. s1 (slot 1, above init) has its call to init queued. Init
    # receives, and its walk chooses s1, which is running then; init is held
    # in take_hold's window, before it takes s1's lock. s2, spinning on the
    # other hart, stops s1 there, and sets it going again well after. The
    # walk read s1 without its lock, so receive must test it again once it
    # holds it, and pass over it: the call of a stopped process waits whole
    # for SIGCONT, and init takes it only then. Taken in the window, the call
    # would be a stopped job's, init's receive ending with the hold. s2 exits
    # with the clock as it stopped s1, or with what a kill returned if not
    # what it should. s2 spins rather than waits, as a hart with nothing to
    # run looks again only at its next tick; and init sets no alarm, whose
    # tick would wait on init's lock, which init holds in the window.
    stopper = f"""
        .gp   USER_GP
        li    s1, 1                        # whom to stop
1:      csrr  t0, time
        li    t1, {TAKE_AT + 20_000 * CHECKED_STEPS}
        blt   t0, t1, 1b
        csrr  s3, time
        {signal("SIGSTOP", "s1").replace("FOR_SELF", "KILL_ANY")}
        mv    a1, a0
        li    t0, KILL_STOPPED
        bne   a0, t0, 3f
2:      csrr  t0, time
        li    t1, {CONT_AT}
        blt   t0, t1, 2b
        {signal("SIGCONT", "s1").replace("FOR_SELF", "KILL_ANY")}
        mv    a1, a0
        li    t0, KILL_CAUGHT
        bne   a0, t0, 3f
        mv    a1, s3
3:      {EXIT}
"""
    receive_at = f"""
6:      csrr  a0, time
        li    t0, {TAKE_AT}
        blt   a0, t0, 6b"""
    init = report(
        spawn(1, "s1"),
        spawn(2, "s2"),
        tell("s1", 0),
        until_state("s1", "ST_CALL"),
        receive_at,
        TAKE_CALL,
        "csrr  a0, time",
        REPLY_42,
        f"{wait_for('s1')}\n        mv a0, a1",
        f"{wait_for('s2')}\n        mv a0, a1",
    )
    kernel = kernel_with("data.s", TAKE_HOLD, f"take_hold: .word {TAKE_HELD}")
    image = build(init, QUEUED_CALLER, stopper, kernel=str(kernel))
    result = run_image(image, harts=2, max_steps=8_000_000)
    out = said(result)
    assert len(out) == 10, result.console
    before, got, after, stopped = out[4], out[5], out[6], out[9]
    # The stop came inside the window: after the walk (a receive's entry and
    # walk take some thousands of steps, not 15,000 per CHECKED_STEPS), and
    # before the hold was out. receive lasted the hold at least either way.
    assert TAKE_AT <= before < TAKE_AT + 1_000, out
    assert before + 15_000 * CHECKED_STEPS < stopped < before + TAKE_HELD, out
    assert after - before > TAKE_HELD, out
    assert got == taken(1), result.console
    # Taken once s1 went on, not as the hold ended: it was stopped.
    assert after > CONT_AT, out
    assert out == [1, 2, 0, L["ST_CALL"], before, taken(1), after, 0, 42, stopped]


# kernel/data.s: how long procinfo's so_far holds, a stretch open in the
# state it read and its time word not yet read (three steps a turn).
INFO_HOLD = "info_hold: .word 0"
INFO_HELD = 100_000
LOOK_AT = 1_000_000  # when init first looks at s1
TAKE_LATE = 50_000  # take_hold's turns, so that s2 takes inside the look


@pytest.mark.parametrize("harts", [3], indirect=True)
def test_a_callers_time_in_calls_never_goes_back_as_its_call_is_taken():
    # Three harts, one each. s1 calls s2 early and waits there, queued. Init
    # looks at s1 twice with proc; s2 takes the call while the first look is
    # held in so_far's window, between reading the stretch s1 is in (its
    # call, since it called) and reading its PCB_TCALL. Proc::enter, as the
    # take moves s1 to ST_REPLY, adds that stretch to PCB_TCALL and starts
    # another: read across it without s1's lock, the stretch counts twice,
    # and the second look, later, shows less time in calls than the first.
    # Under s1's lock the take waits for the look. s2 begins to receive as
    # init looks, both spinning to LOOK_AT, and is held there (take_hold)
    # until the look is under way; the asserts below check that it took
    # inside the look's window rather than trust the order. s2 exits with the clock
    # as it began to receive, and holds the call until both looks are done.
    server = f"""
        .gp   USER_GP
1:      csrr  t0, time
        li    t1, {LOOK_AT}
        blt   t0, t1, 1b
        csrr  s6, time
        {TAKE_CALL}
2:      csrr  t0, time
        li    t1, {LOOK_AT + 12 * INFO_HELD}
        blt   t0, t1, 2b
        {REPLY_42}
        mv    a1, s6
        {EXIT}
"""
    look = "li a0, SYS_PROC\n        mv a1, s1\n        la a2, pinfo\n        sys"
    init = report(
        spawn(1, "s1"),
        spawn(2, "s2"),
        tell("s1", 2),
        f"""
6:      csrr  a0, time
        li    t0, {LOOK_AT}
        blt   a0, t0, 6b""",
        f"{look}\n        lw a0, pinfo + PI_STATE",
        "lw    a0, pinfo + PI_CALL",
        "csrr  a0, time",
        f"{look}\n        lw a0, pinfo + PI_STATE",
        "lw    a0, pinfo + PI_CALL",
        f"{wait_for('s1')}\n        mv a0, a1",
        f"{wait_for('s2')}\n        mv a0, a1",
    )
    kernel = kernel_with("data.s", INFO_HOLD, f"info_hold: .word {INFO_HELD}")
    data = kernel.parent / "data.s"
    text = data.read_text()
    assert text.count(TAKE_HOLD) == 1, "kernel/data.s has changed"
    data.write_text(text.replace(TAKE_HOLD, f"take_hold: .word {TAKE_LATE}"))
    image = build(init, QUEUED_CALLER, server, kernel=str(kernel))
    result = run_image(image, harts=3, max_steps=8_000_000)
    out = said(result)
    assert len(out) == 11, result.console
    before, state1, call1, after, state2, call2 = out[3:9]
    took = out[10] + 3 * TAKE_LATE  # when s2's hold was out, at the soonest
    # s2 was out of its hold inside the first look's window: after the look
    # reached so_far (some thousands of steps, not 15,000 per CHECKED_STEPS),
    # and well before the look's hold was out, as a walk takes some thousands
    # of steps; and the looks saw s1 in its call, then in the call s2 held.
    assert TAKE_LATE < INFO_HELD, "s2's hold must end inside the look's"
    assert before + 15_000 * CHECKED_STEPS < took, out
    assert took + 30_000 * CHECKED_STEPS < before + 3 * INFO_HELD, out
    assert after - before > 3 * INFO_HELD, out
    assert (state1, state2) == (L["ST_CALL"], L["ST_REPLY"]), out
    assert out[:3] == [1, 2, 0] and out[9] == 42, out
    assert call2 >= call1, out


# kernel/data.s: how long interrupted_caller holds (three steps a turn),
# a caller's mark read as this server's and not yet tested under its lock
# (intr_hold), or tested under it and not yet cleared (clear_hold).
INTR_HELD = 300_000
INTR_AT = 300_000  # when s1 first calls


def until(at: int, label: int = 7) -> str:
    """Spin until the clock reaches `at`."""
    return f"""
{label}:      csrr  t0, time
        li    t1, {at}
        blt   t0, t1, {label}b"""


GAP_HELD = 300_000
GAP_AT = 300_000


@pytest.mark.parametrize("harts", [3], indirect=True)
def test_a_mark_made_in_the_walks_lock_gap_is_not_lost():
    # s1 (pid 1) and s3 (pid 3) both call s2 (pid 2), which takes both
    # calls. init signals s1 (caught): mark_held marks it for s2. s2 replies
    # to s1 without receiving, so the mark is stale, then receives: its walk
    # takes s1's mark and holds (intr_hold) with s2's lock held. During the
    # hold init signals s3, whose call s2 still holds: mark_held(s3) waits
    # for s2's lock. The walk finds s1 no longer held and gives s2's lock at
    # its end (p.unlock(); p.lock()): the waiting marker sets s2's INTRS and
    # PENDING and rouses it, but s2 runs, so nothing wakes it. receive then
    # finds no caller and sleeps with the notice waiting (found by the
    # whole-diff review of C1b). Correct: s2's
    # receive gives NOTE_INTR for s3, s2 replies 42, s3 exits 42 * 10 + 1.
    t0 = GAP_AT + 60_000 * CHECKED_STEPS  # signal s1
    t1 = GAP_AT + 100_000 * CHECKED_STEPS  # s2 replies to s1, then receives
    t4 = t1 + 100_000 * CHECKED_STEPS  # signal s3, inside the hold
    caller = f"""
        .gp   USER_GP
        li    a0, SYS_SIGACTION
        li    a1, SIGUSR1
        li    a2, SIG_CATCH
        la    a3, c_h
        sys
        li    a0, SYS_GETPID
        sys
        mv    s6, a0
        li    t0, 1
        bne   s6, t0, 9f
        {until(GAP_AT)}
        li    a0, SYS_CALL
        li    a1, 2
        li    a2, 1
        sys
6:      li    a0, SYS_RECV
        sys
        j     6b
9:      {until(GAP_AT + 10_000 * CHECKED_STEPS, 5)}
        li    a0, SYS_CALL
        li    a1, 2
        li    a2, 3
        sys
        li    t0, 10
        mul   a1, a0, t0
        lw    t0, c_hits
        add   a1, a1, t0
        {EXIT}
c_h:    lw    t0, c_hits
        addi  t0, t0, 1
        sw    t0, c_hits
        li    a0, SYS_SIGRETURN
        sys
        .align 1
c_hits: .word 0
"""
    server = f"""
        .gp   USER_GP
        {until(GAP_AT + 20_000 * CHECKED_STEPS)}
        {TAKE_CALL}
        {TAKE_CALL.replace("5:", "4:").replace("5b", "4b")}
        {until(t1)}
        li    a0, SYS_REPLY
        li    a1, 1
        li    a2, 7
        sys
8:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        bne   a0, t0, 8b
        li    t0, NOTE_INTR
        bne   a1, t0, 8b
        mv    a1, a2
        li    a0, SYS_REPLY
        li    a2, 42
        sys
        j     8b
"""
    init = report(
        spawn(1, "s1"),
        spawn(2, "s2"),
        spawn(1, "s3"),
        until(t0) + "\n        " + signal("SIGUSR1", "s1"),
        until(t4) + "\n        " + signal("SIGUSR1", "s3"),
        f"{wait_for('s3')}\n        mv a0, a1",
        signal("SIGKILL", "s2"),
        wait_for("s2"),
        signal("SIGKILL", "s1"),
        wait_for("s1"),
    )
    kernel = kernel_with("data.s", "intr_hold: .word 0", f"intr_hold: .word {GAP_HELD}")
    image = build(init, caller, server, kernel=str(kernel))
    result = run_image(image, harts=3, max_steps=12_000_000)
    out = said(result)
    assert out[:3] == [1, 2, 3], result.console
    assert len(out) >= 6 and out[5] == 421, result.console
    # It came by the gap: receive looked again once, for s3's mark.
    (seen,) = result.words([image.labels["gap_seen"] + image.symbols["KOFF"]])
    assert seen == 1, seen


@pytest.mark.parametrize("harts", [3], indirect=True)
@pytest.mark.parametrize("hold", ["intr_hold", "clear_hold"])
def test_a_servers_stale_mark_never_erases_the_next_servers_notice(hold):
    # Three harts, one each. s1 calls s2, which takes the call; init sends
    # s1 a caught SIGUSR1, which marks the call held (PCB_INTR, mark_held)
    # for s2. s2 replies without receiving, so the mark is left, and then
    # receives: its walk reads s1's mark as its own, and is held there
    # (intr_hold). Meanwhile s1 calls init, init takes the call, and a second
    # SIGUSR1 marks it held for init, the same word. The walk read s1 without
    # its lock, so it must test the mark again under it and leave it, as s1
    # calls init now: erased, init's receive would give no NOTE_INTR for the
    # call it holds, only its alarm. s1 exits with init's reply * 10 + its
    # handler's runs; s2 prints the clock as it began to receive. Held at
    # clear_hold instead, the walk has tested the mark, and only the caller's
    # lock keeps s1 from calling init before it is cleared.
    t0 = INTR_AT + 60_000 * CHECKED_STEPS  # the first SIGUSR1
    t1 = INTR_AT + 100_000 * CHECKED_STEPS  # s2 replies
    t2 = t1 + 50_000 * CHECKED_STEPS  # s1 calls init
    t3 = t2 + 30_000 * CHECKED_STEPS  # init takes it
    t4 = t3 + 30_000 * CHECKED_STEPS  # the second SIGUSR1
    t5 = t1 + 4 * INTR_HELD  # init receives, past the window
    caller = f"""
        .gp   USER_GP
        li    a0, SYS_SIGACTION
        li    a1, SIGUSR1
        li    a2, SIG_CATCH
        la    a3, c_h
        sys
        {until(INTR_AT)}
        li    a0, SYS_CALL
        li    a1, 2
        li    a2, 1
        sys
        {until(t2)}
        li    a0, SYS_CALL
        li    a1, 0
        li    a2, 2
        li    a3, 0
        li    a4, 0
        li    a5, 0
        sys
        li    t0, 10
        mul   a1, a0, t0
        lw    t0, c_hits
        add   a1, a1, t0
        {EXIT}
c_h:    lw    t0, c_hits
        addi  t0, t0, 1
        sw    t0, c_hits
        li    a0, SYS_SIGRETURN
        sys
        .align 1
c_hits: .word 0
"""
    server = f"""
        .gp   USER_GP
        {until(INTR_AT + 20_000 * CHECKED_STEPS)}
        {TAKE_CALL}
        {until(t1)}
        li    a0, SYS_REPLY
        mv    a1, s4
        li    a2, 7
        sys
        csrr  a0, time
        call  sputn
8:      li    a0, SYS_RECEIVE
        sys
        j     8b
{PUTN.replace("putn", "sputn").replace("digits", "sdigits")}
"""
    init = report(
        spawn(1, "s1"),
        spawn(2, "s2"),
        until(t0) + "\n        " + signal("SIGUSR1", "s1"),
        until(t3) + TAKE_CALL,
        until(t4) + "\n        " + signal("SIGUSR1", "s1"),
        until(t5) + ALARMED_RECEIVE,
        REPLY_42,
        f"{wait_for('s1')}\n        mv a0, a1",
        signal("SIGKILL", "s2"),
        wait_for("s2"),
    )
    kernel = kernel_with("data.s", f"{hold}: .word 0", f"{hold}: .word {INTR_HELD}")
    image = build(init, caller, server, kernel=str(kernel))
    result = run_image(image, harts=3, max_steps=8_000_000)
    out = said(result)
    assert len(out) == 11, result.console
    walked = out[3]
    # s2's walk read s1's mark before s1 called init (a receive reaches it in
    # some thousands of steps, not 15,000 per CHECKED_STEPS), and was still
    # held when the second mark was made.
    assert t1 <= walked and walked + 15_000 * CHECKED_STEPS < t2, out
    assert t4 + 30_000 * CHECKED_STEPS < walked + 3 * INTR_HELD, out
    caught = L["KILL_CAUGHT"]
    assert out[:3] == [1, 2, caught] and out[4:6] == [1 * 10_000 + 2000, caught], out
    assert out[6] == L["FROM_KERNEL"] * 1000 + L["NOTE_INTR"], result.console
    assert out[7:9] == [0, 42 * 10 + 2], out
