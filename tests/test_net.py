"""The network server (tryst/netd, servers/netd/netd.s): it drives the network device
(detrytus platform.md, The network device) and gives frames to and takes
them from its clients. A frame is octets, one per tryte. The tests give
the device a loopback link, which hands every frame sent straight back."""

import shutil
import tempfile
from pathlib import Path

from tests import kernel
from tests.kernel import EXIT, OPEN_NET, ROOT, exit_with, start, wait_for
from tests.kernel import run as run_kernel
from tests.test_files import L, report, said
from tools import fs, server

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


def run(init: str, *args, link="loop", **kwargs):
    """A run with the network server, process 1, started first, and init
    holding its descriptor as NET_FD (OPEN_NET), which the children it
    spawns inherit."""
    return run_kernel(OPEN_NET + init, *args, net=True, link=link, **kwargs)


# What each of protocol 2's calls is now: a descriptor call on NET_FD.
ON_THE_DESCRIPTOR = {
    "NT_SEND": "IO_WRITE",
    "NT_RECEIVE": "IO_READ",
    "NT_LISTEN": "IO_LISTEN",
}


def net_call(op: str, a3: str = "zero", a4: str = "zero") -> str:
    """A call to the network server, on its descriptor for sending,
    receiving and listening, else a plain call; a0 is how it went."""
    if op in ON_THE_DESCRIPTOR:
        return f"""
        li    a0, SYS_IOCALL
        li    a1, NET_FD
        li    a2, {ON_THE_DESCRIPTOR[op]}
        mv    a3, {a3}
        mv    a4, {a4}
        sys"""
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


# netd's failed reply (give_frame, tryst/netd/lib.tst): a reader that ends
# after its frame is copied out but before its answer never had it, so the
# frame stays for the next reader. Nothing lands a kill between the copy
# and the reply, so this runs a netd that kills its first reader there: the
# reply then fails as it does for a reader that ended on its own.
ANSWER = "trysrv::reply(who, length) != 0"
KILL_FIRST_READER = """
static mut KILLED: Word = 0;

// The reader ends between copy and reply, if it is the first.
fn reply_to_killed(who: Word, length: Word) -> Word {
    // SAFETY: one thread, and the call names no memory.
    unsafe {
        if KILLED == 0 {
            KILLED = 1;
            // KILL_ANY: any process it may signal.
            builtin::sys(layout::SYS_KILL, who, layout::KILL_ANY, layout::SIGKILL);
        }
    }
    trysrv::reply(who, length)
}
"""


def netd_killing_its_first_reader() -> Path:
    where = Path(tempfile.mkdtemp(dir=kernel._WORK))
    for part in ("netd", "trysrv"):
        shutil.copytree(ROOT / "tryst" / part, where / "tryst" / part)
    lib = where / "tryst" / "netd" / "lib.tst"
    text = lib.read_text()
    assert text.count(ANSWER) == 1, "tryst/netd/lib.tst has changed"
    lib.write_text(
        text.replace(ANSWER, "reply_to_killed(who, length) != 0") + KILL_FIRST_READER
    )
    # netd.s includes the section beside it.
    server.build("netd", where / "netd-tryst.s", root=where)
    return shutil.copy(ROOT / "servers" / "netd" / "netd.s", where / "netd.s")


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


# --- who may use the network (#281) ------------------------------------------

MARK = "init's own"
MARK_LEN = 14 + len(MARK)
MARKED = f"""
marked: .tryte 255, 255, 255, 255, 255, 255, 2, 0, 0, 0, 0, 1, 0x88, 0xB5
        .ascii "{MARK}"
"""


def plain_call(op: int | str, a3: str = "zero", a4: str = "zero") -> str:
    """A plain call (SYS_CALL) to the network server, as protocol 2 made
    every call: NT_SEND 0, NT_RECEIVE 1, NT_LISTEN 3."""
    return f"""
        CALL_NET
        li    a2, {op}
        mv    a3, {a3}
        mv    a4, {a4}
        sys"""


def test_a_process_not_given_the_network_can_neither_send_nor_read():
    # Only the network server's parent may open it (init, here program 0,
    # which opens it only once the child is done), so an ordinary user's
    # program that finds the server by name is refused frames, though it
    # may ask the address. No frame of its leaves: the first frame back on
    # the loopback link is init's own. Under protocol 2 the send went out
    # and the receive took it back.
    child = report(
        "li a0, SYS_SETUID\n        li a1, 100\n        li a2, 100\n"
        "        li a3, 100\n        sys",
        f"la s1, frame\n        li s2, {FRAME_LEN}\n" + plain_call(0, "s1", "s2"),
        "la s1, rbuf\n        li s2, FRAME_MAX\n" + plain_call(1, "s1", "s2"),
        plain_call(3),
        plain_call("NT_ADDRESS"),
        f"la s1, frame\n        li s2, {FRAME_LEN}\n" + net_call("NT_SEND", "s1", "s2"),
        data=FRAME + "rbuf:   .zero 1800\n",
    )
    init = f"""
        {start(1)}
        mv    s5, a0
        {wait_for("s5")}
        {OPEN_NET}
        la    s1, marked
        li    s2, {MARK_LEN}
        {net_call("NT_SEND", "s1", "s2")}
        bnez  a0, 9f
        la    s1, mbuf
        li    s2, FRAME_MAX
        {net_call("NT_RECEIVE", "s1", "s2")}
        mv    s3, a0
        li    a0, SYS_PUTS
        la    a1, mbuf + 14
        sys
        mv    a0, s3
9:      {exit_with("a0")}
{MARKED}
mbuf:   .zero 1800
"""
    result = run_kernel(init, child, net=True, link="loop")
    e_perm, e_badf = L["E_PERM"], L["E_BADF"]
    assert said(result)[:6] == [0, e_perm, e_perm, e_perm, 0, e_badf], result.console
    assert result.code_of(0) == MARK_LEN, result.console
    assert MARK in result.console and PAYLOAD not in result.console


def test_a_listen_is_told_of_a_frame_that_already_waits():
    # The address call after the wait has the server look at nothing: only
    # the listen itself can have it tell of the frame.
    result = run(
        f"""
        {SEND}
        li    s4, 5000                 # time for the frame to come back
1:      addi  s4, s4, -1
        bnez  s4, 1b
        {net_call("NT_ADDRESS")}
        {net_call("NT_LISTEN")}
        li    a0, SYS_RECEIVE
        sys
        {exit_with("a1")}
{FRAME}
"""
    )
    assert result.code_of(0) == fs.L["NOTE_SIGNAL"], result.console


def test_a_bad_length_is_refused_before_the_link_is_looked_at():
    result = run(
        f"""
        li    s2, 13
        {net_call("NT_SEND", "zero", "s2")}
        mv    s3, a0
        {net_call("NT_RECEIVE", "zero", "s2")}
        li    t0, 100
        mul   s3, s3, t0
        add   a0, a0, s3
        {exit_with("a0")}
""",
        link=None,
    )
    assert result.code_of(0) == 101 * fs.L["E_INVAL"], result.console


def test_a_listen_needs_no_link():
    result = run(f"{net_call('NT_LISTEN')}\n{exit_with('a0')}", link=None)
    assert result.code_of(0) == 0, result.console


def test_a_frame_of_a_header_alone_is_sent():
    result = run(
        f"""
        la    s1, frame
        li    s2, FRAME_MIN
        {net_call("NT_SEND", "s1", "s2")}
        {exit_with("a0")}
{FRAME}
"""
    )
    assert result.code_of(0) == 0, result.console
