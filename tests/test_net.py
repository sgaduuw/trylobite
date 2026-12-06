"""The network server (servers/netd/netd.s): it drives the network device
(detrytus platform.md, The network device) and gives frames to and takes
them from its clients. A frame is octets, one per tryte. The tests give
the device a loopback link, which hands every frame sent straight back."""

import tempfile
from pathlib import Path

from tests import kernel
from tests.kernel import EXIT, ROOT, exit_with, start, wait_for
from tests.kernel import run as run_kernel
from tools import fs

PAYLOAD = "hello, wire"
FRAME_LEN = 14 + len(PAYLOAD)
# A frame to everyone from the interface's own address, of the local
# experimental type 88B5, then the payload: octets, one per tryte.
FRAME = f"""
frame:  .tryte 255, 255, 255, 255, 255, 255, 2, 0, 0, 0, 0, 1, 0x88, 0xB5
        .ascii "{PAYLOAD}"
"""
# A receive says it has room for the longest frame, FRAME_MAX, a page,
# as it must; the frames these tests send are short, and netd copies
# only a frame's own octets, so a buffer in the program's one page holds
# them. A frame read in ends in a 0.
BUFFER = "buf:    .zero 1800"


def run(*args, link="loop", **kwargs):
    """A run with the network server, process 1, started first."""
    return run_kernel(*args, net=True, link=link, **kwargs)


def net_call(op: str, a3: str = "zero", a4: str = "zero") -> str:
    """A call to the network server; a0 is how it went."""
    return f"""
        CALL_NET
        li    a2, {op}
        mv    a3, {a3}
        mv    a4, {a4}
        sys"""


SEND = f"""
        la    s1, frame
        li    s2, {FRAME_LEN}
        {net_call("NT_SEND", "s1", "s2")}"""

RECEIVE = f"""
        la    s1, buf
        li    s2, FRAME_MAX
        {net_call("NT_RECEIVE", "s1", "s2")}"""


def test_a_frame_sent_comes_back_on_a_loopback_link():
    result = run(f"""
        {SEND}
        bnez  a0, 9f
        {RECEIVE}
        mv    s3, a0
        li    a0, SYS_PUTS             # the payload, after the header
        la    a1, buf + 14
        sys
        mv    a0, s3
9:      {exit_with("a0")}
{FRAME}
{BUFFER}
""")
    assert result.code_of(0) == FRAME_LEN, result.console
    assert PAYLOAD in result.console
    # Nobody waits on the network once init is done: the machine stops.
    assert result.exit_code == 0


def test_address_gives_the_interface_address_in_two_halves():
    result = run(f"""
        {net_call("NT_ADDRESS")}
        bnez  a0, 9f
        li    t0, 131072               # 02:00:00
        bne   a1, t0, 8f
        li    t0, 1                    # 00:00:01
        bne   a2, t0, 8f
        li    a0, 0
        j     9f
8:      li    a0, 1
9:      {exit_with("a0")}
""")
    assert result.code_of(0) == 0, result.console


def test_a_reader_waits_for_the_next_frame():
    # Program 1 reads first and waits; init then sends.
    reader = f"""
        {RECEIVE}
        mv    s3, a0
        li    a0, SYS_PUTS
        la    a1, buf + 14
        sys
        {exit_with("s3")}
{BUFFER}
"""
    result = run(
        f"""
        {start(1)}
        mv    s5, a0
        li    s4, 3000                 # time for the reader to wait first
1:      addi  s4, s4, -1
        bnez  s4, 1b
        {SEND}
        mv    s4, a0
        {wait_for("s5")}
        {exit_with("s4")}
{FRAME}
""",
        reader,
    )
    assert result.code_of(0) == 0, result.console
    assert result.code_of(2) == FRAME_LEN, result.console
    assert PAYLOAD in result.console


# A second frame, told from the first by its payload's first octet.
FRAME_B = """
frameb: .tryte 255, 255, 255, 255, 255, 255, 2, 0, 0, 0, 0, 1, 0x88, 0xB5
        .ascii "bravo"
"""
SEND_B = f"""
        la    s1, frameb
        li    s2, 19
        {net_call("NT_SEND", "s1", "s2")}"""

# Send both frames, then make the call s3 is set by, then a whole
# receive: exit with s3 * 1000 plus the received payload's first octet.
TWO_FRAMES_THEN = """
        {send}
        {send_b}
        {first}
        mv    s3, a0
        {receive}
        la    t0, buf + 14
        lt    t1, 0(t0)
        li    t0, 1000
        mul   a1, s3, t0
        add   a1, a1, t1
        {exit}
{frame}
{frame_b}
{buffer}
"""


def two_frames_then(first: str) -> str:
    return TWO_FRAMES_THEN.format(
        send=SEND,
        send_b=SEND_B,
        first=first,
        receive=RECEIVE,
        exit=EXIT,
        frame=FRAME,
        frame_b=FRAME_B,
        buffer=BUFFER,
    )


FRAME_C = """
framec: .tryte 255, 255, 255, 255, 255, 255, 2, 0, 0, 0, 0, 1, 0x88, 0xB5
        .ascii "charlie"
"""


def test_readers_waiting_together_take_frames_in_turn():
    # Three readers wait at once, their calls held in netd's slots for
    # them; three frames go to them in turn, each to its own: netd looks
    # only at the slots its held calls are in, widened as each came.
    reader = f"""
        {RECEIVE}
        la    t0, buf + 14
        lt    a1, 0(t0)
        {EXIT}
{BUFFER}
"""
    sends = []
    for label, n in (("frame", FRAME_LEN), ("frameb", 19), ("framec", 21)):
        sends.append(f"""
        la    s1, {label}
        li    s2, {n}
        {net_call("NT_SEND", "s1", "s2")}""")
    result = run(
        f"""
        {start(1)}
        mv    s5, a0
        {start(1)}
        mv    s6, a0
        {start(1)}
        mv    s7, a0
        li    s4, 9000                 # time for the readers to wait first
1:      addi  s4, s4, -1
        bnez  s4, 1b
{"".join(sends)}
        {wait_for("s5")}
        {wait_for("s6")}
        {wait_for("s7")}
        {exit_with("zero")}
{FRAME}
{FRAME_B}
{FRAME_C}
""",
        reader,
    )
    assert result.code_of(0) == 0, result.console
    firsts = [c for p, c in sorted(result.exits()) if p >= 2]
    assert firsts == [ord("h"), ord("b"), ord("c")], result.console


def test_a_receive_too_small_for_any_frame_is_refused_and_takes_none():
    # A receive smaller than FRAME_MAX is refused as it arrives, so the
    # first frame is still there for the next.
    result = run(
        two_frames_then(
            f"""
        la    s1, buf
        li    s2, 10
        {net_call("NT_RECEIVE", "s1", "s2")}"""
        )
    )
    assert result.code_of(0) == 1000 * fs.L["E_INVAL"] + ord("h"), result.console


def test_a_receive_that_cannot_copy_out_keeps_the_frame():
    result = run(
        two_frames_then(
            f"""
        li    s1, V_USER + 9842 - 10   # runs past the caller's page
        li    s2, FRAME_MAX
        {net_call("NT_RECEIVE", "s1", "s2")}"""
        )
    )
    assert result.code_of(0) == 1000 * fs.L["E_FAULT"] + ord("h"), result.console


def test_a_listener_whose_receive_faults_is_told_again():
    # The listener is told of the frame, and its receive cannot copy it
    # out: the frame stays, and is news to it again, so it is told once
    # more and its next receive takes it.
    listener = f"""
        {net_call("NT_LISTEN")}
        bnez  a0, 9f
        li    s4, 0                    # s4: the receives tried
1:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        bne   a0, t0, 1b
        li    t0, NOTE_SIGNAL
        bne   a1, t0, 1b
        la    s1, buf
        bnez  s4, 2f
        li    s1, V_USER + 9842 - 10   # the first runs past the page
2:      addi  s4, s4, 1
        li    s2, FRAME_MAX
        {net_call("NT_RECEIVE", "s1", "s2")}
        li    t0, E_FAULT
        beq   a0, t0, 1b
        mv    s3, a0
        li    a0, SYS_PUTS
        la    a1, buf + 14
        sys
        li    t0, 100
        mul   a0, s3, t0
        add   a0, a0, s4
9:      {exit_with("a0")}
{BUFFER}
"""
    result = run(
        f"""
        {start(1)}
        mv    s5, a0
        li    s4, 3000                 # time for the listener to listen
1:      addi  s4, s4, -1
        bnez  s4, 1b
        {SEND}
        mv    s4, a0
        {wait_for("s5")}
        {exit_with("s4")}
{FRAME}
""",
        listener,
    )
    assert result.code_of(0) == 0, result.console
    assert result.code_of(2) == FRAME_LEN * 100 + 2, result.console
    assert PAYLOAD in result.console


def test_bad_lengths_are_refused():
    result = run(f"""
        la    s1, frame
        li    s2, FRAME_MIN - 1
        {net_call("NT_SEND", "s1", "s2")}
        mv    s3, a0
        li    s2, FRAME_MAX + 1
        {net_call("NT_SEND", "s1", "s2")}
        mv    s4, a0
        {net_call("NT_RECEIVE", "s1", "zero")}
        mv    s5, a0
        la    s1, buf
        li    s2, FRAME_MAX - 1        # too small for the longest frame
        {net_call("NT_RECEIVE", "s1", "s2")}
        mv    s6, a0
        {SEND}
        la    s1, buf
        li    s2, FRAME_MAX            # big enough
        {net_call("NT_RECEIVE", "s1", "s2")}
        mv    s7, a0
        li    t0, E_INVAL
        li    a0, 0
        bne   s3, t0, 8f
        bne   s4, t0, 8f
        bne   s5, t0, 8f
        bne   s6, t0, 8f
        li    t0, {FRAME_LEN}
        beq   s7, t0, 9f
8:      li    a0, 1
9:      {exit_with("a0")}
{FRAME}
{BUFFER}
""")
    assert result.code_of(0) == 0, result.console


def test_a_page_sized_frame_passes_netd():
    # A frame of a page, FRAME_MAX octets, octet i being i mod 251 (from
    # the header on: the loopback link reads no address), goes out from
    # the heap and comes back into it, cleared meanwhile: exit with the
    # length received, or minus one plus the first octet that is wrong.
    result = run(f"""
        li    a0, SYS_BRK
        li    a1, V_USER + 9842 + PAGE
        sys
        li    t0, V_USER + 9842
        li    t1, 0
1:      li    t2, 251
        rem   t2, t1, t2
        add   t3, t0, t1
        st    t2, 0(t3)
        addi  t1, t1, 1
        li    t2, PAGE
        blt   t1, t2, 1b
        li    s1, V_USER + 9842
        li    s2, PAGE
        {net_call("NT_SEND", "s1", "s2")}
        bnez  a0, 9f
        li    t1, 0                    # cleared, so what comes back is new
2:      add   t3, t0, t1
        st    zero, 0(t3)
        addi  t1, t1, 1
        li    t2, PAGE
        blt   t1, t2, 2b
        {net_call("NT_RECEIVE", "s1", "s2")}
        mv    s3, a0
        li    t1, 0
3:      li    t2, 251
        rem   t2, t1, t2
        add   t3, t0, t1
        lt    t4, 0(t3)
        bne   t2, t4, 8f
        addi  t1, t1, 1
        blt   t1, s3, 3b
        mv    a0, s3
        j     9f
8:      li    a0, -1
        sub   a0, a0, t1
9:      {exit_with("a0")}
""")
    assert result.code_of(0) == fs.L["PAGE"], result.console


def test_without_a_link_sends_and_receives_fail():
    result = run(
        f"""
        {SEND}
        mv    s3, a0
        {RECEIVE}
        li    t0, E_IO
        li    a1, 0
        bne   a0, t0, 8f
        beq   s3, t0, 9f
8:      li    a1, 1
9:      {EXIT}
{FRAME}
{BUFFER}
""",
        link=None,
    )
    assert result.code_of(0) == 0, result.console


def test_an_armed_device_does_not_keep_the_machine_on_for_nobody():
    # A driver arms the network device and waits in receive; once init is
    # done nobody waits on anything, so a frame could serve nobody, and the
    # machine stops rather than waiting for one.
    driver = """
        li    a0, SYS_DRIVE
        li    a1, SRC_NET
        sys
        li    a0, SYS_ARM
        li    a1, SRC_NET
        sys
1:      li    a0, SYS_RECEIVE
        sys
        j     1b
"""
    result = run_kernel(
        f"""
        {start(1)}
        li    s4, 3000                 # time for the driver to arm
1:      addi  s4, s4, -1
        bnez  s4, 1b
        li    a1, 0
        {EXIT}
""",
        driver,
        link="loop",
    )
    assert "all processes exited" in result.console, result.console


def test_a_listener_is_told_of_a_frame_and_takes_it():
    # Program 1 listens, and waits in its own receive for the server's
    # notice; init then sends, and the listener takes the frame at once.
    listener = f"""
        {net_call("NT_LISTEN")}
        bnez  a0, 9f
1:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        bne   a0, t0, 1b
        li    t0, NOTE_SIGNAL
        bne   a1, t0, 1b
        {RECEIVE}
        mv    s3, a0
        li    a0, SYS_PUTS
        la    a1, buf + 14
        sys
        mv    a0, s3
9:      {exit_with("a0")}
{BUFFER}
"""
    result = run(
        f"""
        {start(1)}
        mv    s5, a0
        li    s4, 3000                 # time for the listener to listen
1:      addi  s4, s4, -1
        bnez  s4, 1b
        {SEND}
        mv    s4, a0
        {wait_for("s5")}
        {exit_with("s4")}
{FRAME}
""",
        listener,
    )
    assert result.code_of(0) == 0, result.console
    assert result.code_of(2) == FRAME_LEN, result.console
    assert PAYLOAD in result.console
    assert result.exit_code == 0


def test_a_listener_alone_does_not_keep_the_machine_on():
    listener = f"""
        {net_call("NT_LISTEN")}
1:      li    a0, SYS_RECEIVE
        sys
        j     1b
"""
    result = run(
        f"""
        {start(1)}
        li    s4, 3000
1:      addi  s4, s4, -1
        bnez  s4, 1b
        li    a1, 0
        {EXIT}
""",
        listener,
    )
    assert "all processes exited" in result.console, result.console


# netd's failed reply (nt_rx): a reader that ends after its frame is
# copied out but before its answer never had it, so the frame stays for
# the next reader. Nothing lands a kill between the copy and the reply,
# so this runs a copy of netd that kills its first reader there: the
# reply then fails as it does for a reader that ended on its own.
ANSWER = """        bnez  a0, 2f
        li    a0, SYS_REPLY
        mv    a1, s0
        mv    a2, s3
        sys
"""
KILL_FIRST_READER = """        bnez  a0, 2f
        lw    t0, nt_killed
        bnez  t0, 7f
        li    t0, 1
        sw    t0, nt_killed
        li    a0, SYS_KILL             # the reader ends between copy and reply
        mv    a1, s0
        li    a2, KILL_ANY             # any process it may signal
        li    a3, SIGKILL
        sys
7:      li    a0, SYS_REPLY
        mv    a1, s0
        mv    a2, s3
        sys
"""


def netd_killing_its_first_reader() -> Path:
    text = (ROOT / "servers" / "netd" / "netd.s").read_text()
    assert text.count(ANSWER) == 1, "servers/netd/netd.s has changed"
    assert text.count('nt_name: .string "net"') == 1, "servers/netd/netd.s has changed"
    text = text.replace(ANSWER, KILL_FIRST_READER).replace(
        'nt_name: .string "net"', 'nt_killed: .word 0\nnt_name: .string "net"'
    )
    path = Path(tempfile.mkdtemp(dir=kernel._WORK)) / "netd.s"
    path.write_text(text)
    return path


def test_a_frame_whose_reader_ends_before_its_answer_stays(monkeypatch):
    monkeypatch.setitem(kernel.SERVERS, "net", str(netd_killing_its_first_reader()))
    reader = f"""
        la    s1, rbuf
        li    s2, FRAME_MAX
        {net_call("NT_RECEIVE", "s1", "s2")}
        {exit_with("a0")}
rbuf:   .zero 1800
"""
    result = run(
        f"""
        {start(1)}
        mv    s5, a0                   # s5: the reader
1:      li    a0, SYS_YIELD            # until the network server holds
        sys                            # its receive
        li    a0, SYS_PROC
        mv    a1, s5
        la    a2, pinfo
        sys
        la    t0, pinfo
        lw    t0, PI_STATE(t0)
        li    t1, ST_REPLY
        bne   t0, t1, 1b
        {SEND}
        {SEND_B}
        {wait_for("s5")}
        mv    s3, a0                   # s3: how the reader ended
        {RECEIVE}
        la    t0, buf + 14
        lt    t1, 0(t0)
        li    t0, 1000
        mul   a1, s3, t0
        add   a1, a1, t1
        li    a0, SYS_EXIT
        sys
        .align 1
pinfo:  .words PROCINFO / 3
{FRAME}
{FRAME_B}
{BUFFER}
""",
        reader,
    )
    # The first frame, A ("hello, wire"), not B ("bravo"): the reader
    # killed before its answer did not take it.
    assert result.code_of(0) == 1000 * fs.L["WAIT_KILLED"] + ord("h"), result.console
