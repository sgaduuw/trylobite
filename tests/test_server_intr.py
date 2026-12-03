"""The pipe and console servers answer NOTE_INTR (docs/kernel.md,
Signals): a caller whose call they hold has a caught signal waiting, and
they answer the call as it stands. A read they hold has taken nothing, so
it answers E_INTR and nothing is lost; a pipe write held part-way answers
the count that went in, so the rest is written once, not twice. An
ignored signal tells no server, and the call goes on as if nothing came.

Each client catches SIGUSR1 (or SIGINT) with test_signals' handler c_h,
which counts its runs in c_hits. The server is process 1, so the first
child is process 2."""

import re

import pytest

from tests.kernel import EXIT, GETC, build, debug_session, wait_for
from tests.kernel import run as run_kernel
from tests.test_files import L, report, said
from tests.test_pipes import PINFO, PIPE, held, io, spawn
from tests.test_signals import action, catch, child, kill

HARTS = pytest.mark.parametrize("harts", [1, 3])


def waited(pid: str) -> str:
    """Wait for child pid; report then prints how it ended, and its code."""
    return f"{wait_for(pid)}\n        mv s7, a1\n        call putn\n        mv a0, s7"


def close(fd: int) -> str:
    return f"li a0, SYS_CLOSE\n        li a1, {fd}\n        sys"


# --- the pipe server --------------------------------------------------------

# The reader: two reads of the pipe's read end, descriptor 0, inherited
# from init. It exits with the first read's result * 1,000,000 + c_hits *
# 100,000 + the second's * 1000 + the first tryte it read.
TWO_READS = f"""
        {io("SYS_READ", 0, "cbuf", 5)}
        mv    s4, a0
        {io("SYS_READ", 0, "cbuf", 5)}
        li    t0, 1000
        mul   a1, a0, t0
        lt    t0, cbuf
        add   a1, a1, t0
        li    t0, 1000000
        mul   t0, s4, t0
        add   a1, a1, t0
        lw    t0, c_hits
        li    t1, 100000
        mul   t0, t0, t1
        add   a1, a1, t0
        {EXIT}
cbuf:   .zero 5"""

# init: a pipe whose two ends the reader inherits, the reader held on it
# while it is empty, the signal, and then a tryte written.
READ_THEN_WRITE = report(
    PIPE,
    spawn(1, "s1"),
    held("s1"),
    kill("SIGUSR1", "s1"),
    io("SYS_WRITE", 1, "msg", 1),
    waited("s1"),
    data=PINFO + 'msg: .string "x"\n',
)


def two_reads(caught: int, first: int) -> int:
    return first * 1_000_000 + caught * 100_000 + 1000 + ord("x")


@HARTS
def test_a_held_pipe_read_answers_e_intr_and_the_next_read_gets_the_data(harts):
    # The read waits on an empty pipe when the signal comes: the pipe
    # server answers E_INTR, the handler runs once, and the tryte written
    # after it goes to the reader's next read, not the read it ended.
    result = run_kernel(
        READ_THEN_WRITE, child(catch("SIGUSR1") + TWO_READS), pipes=True, harts=harts
    )
    assert said(result) == [
        *(0, 0, 0, L["KILL_CAUGHT"], 1),
        *(L["WAIT_EXITED"], two_reads(1, L["E_INTR"])),
    ]


@HARTS
def test_an_ignored_signal_leaves_a_pipe_read_held(harts):
    # The reader ignores SIGUSR1: no server hears of it, and its one
    # read, still held, gets the tryte written after the signal.
    reader = child(
        f"""{action("SIGUSR1", "SIG_IGN")}
        {io("SYS_READ", 0, "cbuf", 5)}
        li    t0, 1000
        mul   a1, a0, t0
        lt    t0, cbuf
        add   a1, a1, t0
        lw    t0, c_hits
        li    t1, 100000
        mul   t0, t0, t1
        add   a1, a1, t0
        {EXIT}
cbuf:   .zero 5"""
    )
    result = run_kernel(READ_THEN_WRITE, reader, pipes=True, harts=harts)
    assert said(result) == [
        *(0, 0, 0, L["KILL_CAUGHT"], 1),
        *(L["WAIT_EXITED"], 1000 + ord("x")),
    ]


@HARTS
def test_a_stopped_pipe_reader_is_answered_and_the_tryte_waits_for_it(harts):
    # The reader catches nothing and is stopped while its read waits: the
    # kernel tells the pipe server, which answers E_INTR, so the tryte
    # written while it is stopped stays in the pipe. After SIGCONT the
    # reader's first read returns E_INTR and its second gets the tryte.
    init = report(
        PIPE,
        spawn(1, "s1"),
        held("s1"),
        kill("SIGSTOP", "s1"),
        io("SYS_WRITE", 1, "msg", 1),
        kill("SIGCONT", "s1"),
        waited("s1"),
        data=PINFO + 'msg: .string "x"\n',
    )
    result = run_kernel(init, child(TWO_READS), pipes=True, harts=harts)
    assert said(result) == [
        *(0, 0, 0, L["KILL_STOPPED"], 1, L["KILL_CAUGHT"]),
        *(L["WAIT_EXITED"], two_reads(0, L["E_INTR"])),
    ]


# The writer: n trytes, the k-th k % 7 + 1, written to the pipe's write
# end, descriptor 1, after closing its read end: first `first` of them,
# then the rest, a write at a time, a write E_INTR ends made again whole,
# as trystd's would be, and one that answers a count followed by the
# rest. With `tell`, it tells init once the first write is answered. It
# exits with the first write's result * 10,000,000 + c_hits * 1,000,000
# + the second's * 1000 + how many writes it made.
def writer(first: int, n: int, tell: bool = False) -> str:
    told = "li a0, SYS_SEND\n        li a1, 0\n        li a2, 1\n        sys"
    return child(
        f"""{catch("SIGUSR1")}
        {close(0)}
        la    t0, cdata
        li    t1, 0
1:      li    t2, 7
        rem   t2, t1, t2
        addi  t2, t2, 1
        st    t2, 0(t0)
        addi  t0, t0, 1
        addi  t1, t1, 1
        li    t2, {n}
        blt   t1, t2, 1b
        li    s5, 0                    # s5: how much went in
        li    s6, 0                    # s6: writes made
        li    s8, 0                    # s8: the second's result
        li    a3, {first}
2:      li    a0, SYS_WRITE
        li    a1, 1
        la    a2, cdata
        add   a2, a2, s5
        sys
        addi  s6, s6, 1
        li    t0, 1
        bne   s6, t0, 3f
        mv    s4, a0                   # s4: the first's result
        {told if tell else ""}
        mv    a0, s4
3:      li    t0, 2
        bne   s6, t0, 4f
        mv    s8, a0
4:      li    t0, E_INTR
        beq   a0, t0, 5f
        bltz  a0, 6f                   # anything else: stop
        add   s5, s5, a0
5:      li    a3, {n}
        sub   a3, a3, s5
        bnez  a3, 2b
6:      mv    a1, s6
        li    t0, 1000
        mul   t0, s8, t0
        add   a1, a1, t0
        li    t0, 10000000
        mul   t0, s4, t0
        add   a1, a1, t0
        lw    t0, c_hits
        li    t1, 1000000
        mul   t0, t0, t1
        add   a1, a1, t0
        {EXIT}
cdata:  .zero {n}"""
    )


DRAIN = """
        li    s3, 0                    # s3: the sum
        li    s4, 0                    # s4: how many
1:      li    a0, SYS_READ
        li    a1, 0
        la    a2, buf
        li    a3, 100
        sys
        blez  a0, 3f
        add   s4, s4, a0
        la    t0, buf
        add   t1, t0, a0
2:      lt    t2, 0(t0)
        add   s3, s3, t2
        addi  t0, t0, 1
        blt   t0, t1, 2b
        j     1b
3:      li    t0, 100000
        mul   a0, s4, t0
        add   a0, a0, s3"""


def write_signalled(told: bool = False) -> str:
    """init: the writer held, signalled, and the pipe drained."""
    return report(
        PIPE,
        spawn(1, "s1"),
        close(1),
        ("li a0, SYS_RECV\n        sys\n" if told else "") + held("s1"),
        kill("SIGUSR1", "s1"),
        DRAIN,
        waited("s1"),
        data=PINFO,
    )


def drained(n: int) -> int:
    return n * 100_000 + sum(k % 7 + 1 for k in range(n))


@HARTS
def test_a_part_way_pipe_write_answers_its_count_and_the_rest_goes_once(harts):
    # 1,000 trytes into a pipe that holds 729 nobody reads: the write is
    # held with 729 in when the signal comes, and answers 729. The writer
    # writes the other 271 after its handler, and init reads 1,000, each
    # once.
    result = run_kernel(write_signalled(), writer(1000, 1000), pipes=True, harts=harts)
    assert said(result) == [
        *(0, 0, 0, 0, L["KILL_CAUGHT"], drained(1000)),
        *(L["WAIT_EXITED"], 729 * 10_000_000 + 1_000_000 + 271 * 1000 + 2),
    ]


@HARTS
def test_a_pipe_write_held_with_nothing_in_answers_e_intr(harts):
    # The first write fills the pipe (729 of 734) and is answered; the
    # second, the other five, waits with none of them in when the signal
    # comes: E_INTR, and a third write puts all five in.
    result = run_kernel(
        write_signalled(told=True), writer(729, 734, tell=True), pipes=True, harts=harts
    )
    assert said(result) == [
        *(0, 0, 0, 0, L["KILL_CAUGHT"], drained(734)),
        *(L["WAIT_EXITED"], 729 * 10_000_000 + 1_000_000 + L["E_INTR"] * 1000 + 3),
    ]


# --- the console server -----------------------------------------------------

# run closes the console behind its input, and the server reads all of it
# at once while the console has a foreground, so a key typed ahead lands
# before the read. These tests type into the debugger instead, which
# keeps the console open, a wait at a time (tests/test_waiting_getc.py):
# each key comes while the reader's call is held.
WAIT = "step 300000\n"
CTRL_C = "\x03"
CTRL_Z = "\x1a"

# init: start the reader, which says when it has set its signals, give
# it the console, tell it to read, and wait for it.
CONSOLE_INIT = f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        li    a0, SYS_RECV
        sys
        CALL_CONSOLE
        li    a2, CN_FOREGROUND
        mv    a3, s1
        sys
        li    a0, SYS_SEND
        mv    a1, s1
        li    a2, 1
        sys
        {wait_for("s1")}
        li    a1, 0
        {EXIT}
"""


def console_reader(signals: str) -> str:
    """Program 1: set its signals, tell init, wait for its word, then
    two descriptor reads of the console of up to 9 code points each. It
    exits with the first read's result * 1,000,000 + c_hits * 100,000 +
    the second's * 1000 + the first code point it read."""
    return child(
        f"""{signals}
        li    a0, SYS_SEND
        li    a1, 0
        li    a2, 1
        sys
        li    a0, SYS_RECV
        sys
        CALL_CONSOLE
        li    a2, CN_OPEN
        sys
        mv    s3, a0                   # s3: the console's descriptor
        li    a0, SYS_READ
        mv    a1, s3
        la    a2, cbuf
        li    a3, 9
        sys
        mv    s4, a0
        li    t0, 0
        bltz  a0, 1f
        lt    t0, cbuf                 # what it read, if it read
1:      mv    s5, t0
        li    a0, SYS_READ
        mv    a1, s3
        la    a2, cbuf
        li    a3, 9
        sys
        li    t0, 1000
        mul   a1, a0, t0
        bnez  s5, 2f
        lt    s5, cbuf
2:      add   a1, a1, s5
        li    t0, 1000000
        mul   t0, s4, t0
        add   a1, a1, t0
        lw    t0, c_hits
        li    t1, 100000
        mul   t0, t0, t1
        add   a1, a1, t0
        {EXIT}
cbuf:   .zero 9"""
    )


def reader_code(session: str) -> int:
    m = re.search(r"process 2 exited with code (-?\d+)", session)
    assert m, session
    return int(m.group(1))


def typed(*keys: str) -> str:
    """The debugger's script: a wait, then each key and a wait, then
    eof."""
    return WAIT + "".join(f"input {k}\n{WAIT}" for k in keys) + "eof\ncontinue\n"


@HARTS
@pytest.mark.parametrize(
    ("sig", "key"), [("SIGINT", CTRL_C), ("SIGTSTP", CTRL_Z)], ids=["ctrl-c", "ctrl-z"]
)
def test_a_key_whose_signal_is_ignored_leaves_the_console_read_held(harts, sig, key):
    # The reader ignores the key's signal: its read stays held, and gets
    # the line typed after the key; its second read gets the end.
    image = build(CONSOLE_INIT, console_reader(action(sig, "SIG_IGN")), console=True)
    session = debug_session(image, typed(key, "line\\n"), harts=harts)
    assert reader_code(session) == 5 * 1_000_000 + ord("l"), session


@HARTS
@pytest.mark.parametrize(
    ("sig", "key"), [("SIGINT", CTRL_C), ("SIGTSTP", CTRL_Z)], ids=["ctrl-c", "ctrl-z"]
)
def test_a_key_to_a_reader_catching_its_signal_answers_its_read_e_intr_once(
    harts, sig, key
):
    # The reader catches the key's signal: its held read answers E_INTR,
    # the handler runs once, and its second read gets the line typed after.
    image = build(CONSOLE_INIT, console_reader(catch(sig)), console=True)
    session = debug_session(image, typed(key, "line\\n"), harts=harts)
    code = L["E_INTR"] * 1_000_000 + 100_000 + 5 * 1000 + ord("l")
    assert reader_code(session) == code, session


@HARTS
def test_input_typed_after_ctrl_z_stops_a_reader_is_not_the_stopped_readers(harts):
    # The kernel tells the console server that Ctrl-Z stopped its held
    # reader, and the server answers the read E_INTR (it reads again once
    # it goes on) before it gives out the q typed with the key. Otherwise
    # the stopped reader keeps its read, and the q goes to it rather than
    # to init, which takes the console back and reads: init would get the
    # later z.
    reader = child(
        f"""li    a0, SYS_SEND
        li    a1, 0
        li    a2, 1
        sys
        li    a0, SYS_RECV
        sys
1:      {GETC}
        li    t0, E_INTR
        beq   a0, t0, 1b
        mv    a1, a0
        {EXIT}"""
    )
    init = f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        li    a0, SYS_RECV
        sys
        CALL_CONSOLE
        li    a2, CN_FOREGROUND
        mv    a3, s1
        sys
        li    a0, SYS_SEND
        mv    a1, s1
        li    a2, 1
        sys
        li    a0, SYS_WAITPID
        mv    a1, s1
        li    a2, WAIT_UNTRACED
        sys
        CALL_CONSOLE
        li    a2, CN_FOREGROUND
        li    a3, NO_FOREGROUND
        sys
        {GETC}
        mv    s4, a0
        li    a0, SYS_KILL
        mv    a1, s1
        li    a2, FOR_SELF
        li    a3, SIGKILL
        sys
        {wait_for("s1")}
        mv    a1, s4
        {EXIT}
"""
    image = build(init, reader, console=True)
    session = debug_session(image, typed(CTRL_Z + "q", "z"), harts=harts)
    m = re.search(r"process 0 exited with code (-?\d+)", session)
    assert m and int(m.group(1)) == ord("q"), session


# init's side of a stopped foreground, as a shell's: start program 1 in a
# group of its own, wait for its word, give the group the console and
# tell it to go; once it stops, take the console for init, read two code
# points, end the job and exit with the first * 1000 + the second.
# `between` comes after the first child is started.
def stopped_job_init(between: str = "", after: str = "") -> str:
    """`after`, if given, replaces the end: the job killed and init's exit."""
    end = (
        after
        or f"""
        li    a0, SYS_KILLPG
        mv    a1, s1
        li    a2, FOR_SELF
        li    a3, SIGKILL
        sys
        {wait_for("s1")}
        li    t0, 1000
        mul   a1, s4, t0
        add   a1, a1, s5
        {EXIT}"""
    )
    return f"""
        .gp   USER_GP
        li    a0, SYS_SETPGRP
        li    a1, PGRP_CHILDREN
        li    a2, PGRP_NEW
        li    a3, 0
        sys
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        li    a0, SYS_RECV
        sys
        {between}
        CALL_CONSOLE
        li    a2, CN_FOREGROUND
        mv    a3, s1
        sys
        li    a0, SYS_SEND
        mv    a1, s1
        li    a2, 1
        sys
        li    a0, SYS_WAITPID
        mv    a1, s1
        li    a2, WAIT_UNTRACED
        sys
        CALL_CONSOLE
        li    a2, CN_FOREGROUND
        li    a3, 0
        sys
        {GETC}
        mv    s4, a0
        {GETC}
        mv    s5, a0
        {end}
"""


def init_code(session: str) -> int:
    m = re.search(r"process 0 exited with code (-?\d+)", session)
    assert m, session
    return int(m.group(1))


@HARTS
def test_a_stopped_foregrounds_read_on_another_thread_is_answered(harts):
    # The reader's second thread reads the console while its first waits
    # to join it. Ctrl-Z stops the process; the kernel names the held
    # thread, and the server answers its read, so the q typed with the key
    # stays for init, and the r after it too.
    reader = child(
        f"""li    a0, SYS_SEND
        li    a1, 0
        li    a2, 1
        sys
        li    a0, SYS_RECV
        sys
        li    a0, SYS_THREAD
        la    a1, t_read
        li    a2, V_USER - 3000
        li    a3, 0
        li    a4, 0
        sys
        mv    a1, a0
        li    a0, SYS_JOIN
        li    a2, JOIN_WAIT
        sys
        {EXIT}
t_read:
1:      {GETC}
        li    t0, E_INTR
        beq   a0, t0, 1b
        mv    a1, a0
        li    a0, SYS_TEXIT
        sys"""
    )
    image = build(stopped_job_init(), reader, console=True)
    session = debug_session(image, typed(CTRL_Z + "q", "r"), harts=harts)
    assert init_code(session) == ord("q") * 1000 + ord("r"), session


@HARTS
def test_a_job_member_ignoring_sigtstp_takes_none_of_the_shells_input(harts):
    # A job of two: its leader stops at Ctrl-Z, its other member ignores
    # SIGTSTP and goes on, its read held. No stop names that read; once
    # init takes the console back, the member reads from the background,
    # so the server sends its group SIGTTIN and ends its read, and the q
    # and r typed then are init's, not the member's.
    leader = """
        .gp   USER_GP
        li    a0, SYS_SEND
        li    a1, 0
        li    a2, 1
        sys
1:      li    a0, SYS_RECV
        sys
        j     1b"""
    member = f"""
        .gp   USER_GP
        li    a0, SYS_SIGACTION
        li    a1, SIGTSTP
        li    a2, SIG_IGN
        sys
        li    a0, SYS_SEND
        li    a1, 0
        li    a2, 1
        sys
        li    a0, SYS_RECV
        sys
        CALL_CONSOLE
        li    a2, CN_OPEN
        sys
        mv    a1, a0
        li    a0, SYS_READ
        la    a2, cbuf
        li    a3, 9
        sys
        li    t0, 1000
        mul   a1, a0, t0
        lt    t0, cbuf
        add   a1, a1, t0
        {EXIT}
cbuf:   .zero 9"""
    # The member joins the leader's group, and init tells it to read once
    # the group has the console: before the leader is told to go, which
    # the shared helper does.
    join = """
        li    a0, SYS_SETPGRP
        li    a1, PGRP_CHILDREN
        mv    a2, s1
        li    a3, 0
        sys
        li    a0, SYS_SPAWN
        li    a1, 2
        sys
        mv    s2, a0
        li    a0, SYS_RECV
        sys
        CALL_CONSOLE
        li    a2, CN_FOREGROUND
        mv    a3, s1
        sys
        li    a0, SYS_SEND
        mv    a1, s2
        li    a2, 1
        sys
1:      li    a0, SYS_YIELD
        sys
        li    a0, SYS_PROC
        mv    a1, s2
        la    a2, pinfo
        sys
        lw    t0, pinfo + PI_STATE
        li    t1, ST_REPLY
        bne   t0, t1, 1b"""
    init = stopped_job_init(join) + PINFO
    image = build(init, leader, member, console=True)
    session = debug_session(image, typed(CTRL_Z, "qr", "s"), harts=harts)
    assert init_code(session) == ord("q") * 1000 + ord("r"), session


# --- a call still queued when its process stops ------------------------------
#
# receive never hands a server a queued call (ST_CALL) of a stopped or
# held process (signal::halted). The job's first thread keeps the console
# server busy with one long write, and its second calls getc meanwhile,
# so that call is queued, not yet held, when Ctrl-Z typed during the
# write stops the job (Granny's reproduction, 2026-12-03 review). With
# `join`, the first thread then waits for the second and exits with its
# code; else it yields for ever.
HEAP = "V_USER + 9842"  # the first tryte past a one-page image (SYS_BRK)
KEY_AT = 700_000  # mid-write: it runs from about 400,000 to 2,800,000
READER_SLOT = 3  # init 0, the console server 1, the job 2, its thread 3


def queued_reader(join: bool = False) -> str:
    rest = (
        "mv    a1, s3\n        li    a0, SYS_JOIN\n        li    a2, JOIN_WAIT\n"
        f"        sys\n        {EXIT}"
        if join
        else "1:      li    a0, SYS_YIELD\n        sys\n        j     1b"
    )
    return f"""
        .gp   USER_GP
        li    a0, SYS_BRK
        li    a1, {HEAP} + PAGE * 16
        sys
        li    a0, SYS_SEND
        li    a1, 0
        li    a2, 1
        sys
        li    a0, SYS_RECV
        sys
        li    a0, SYS_THREAD
        la    a1, t_read
        li    a2, V_USER - 3000
        li    a3, 0
        li    a4, 0
        sys
        mv    s3, a0                   # s3: the second thread
        CALL_CONSOLE
        li    a2, CN_WRITE
        li    a3, {HEAP}
        li    a4, PAGE * 16
        sys
        {rest}
t_read:
        li    t1, 2000
2:      addi  t1, t1, -1
        bnez  t1, 2b
3:      {GETC}
        li    t0, E_INTR
        beq   a0, t0, 3b
        mv    a1, a0
        li    a0, SYS_TEXIT
        sys"""


def queued_session(image, harts: int, keys: list[str]) -> tuple[str, list[int]]:
    """The session, typing CTRL_Z + keys[0] at KEY_AT and each later key
    after waits; and the reader thread's PCB_STATE and PCB_PEER just
    before the first key. The process table's address comes from a first
    run to the same step (the debugger cannot follow a pointer); boot
    puts it in the same place each time."""
    k, labels = image.symbols, image.labels
    first = debug_session(
        image, f"step {KEY_AT}\nxp {labels['procs_at'] + k['KOFF']} 1\n", harts=harts
    )
    (at,) = re.findall(r"^ *-?\d+  +(-?\d+)  0t[-0+]{27}$", first, re.M)
    record = int(at) - k["DMAP"] + READER_SLOT * k["PCB_SIZE"]
    look = f"xp {record + k['PCB_STATE']} 1\nxp {record + k['PCB_PEER']} 1\n"
    script = f"step {KEY_AT}\n{look}input {CTRL_Z}{keys[0]}\n" + WAIT * 20
    script += "".join(f"input {key}\n" + WAIT * 5 for key in keys[1:])
    session = debug_session(image, script + "eof\ncontinue\n", harts=harts)
    words = re.findall(r"^ *-?\d+  +(-?\d+)  0t[-0+]{27}$", session, re.M)
    return session, [int(w) for w in words[:2]]


def assert_queued(guard: list[int]) -> None:
    """The keys came while the reader thread's getc was queued, not held."""
    assert guard == [L["ST_CALL"], 1], guard


@HARTS
def test_a_read_queued_when_ctrl_z_stops_its_process_takes_none_of_the_shells_input(
    harts,
):
    # The q typed with the key and the r after it are init's, as for a
    # read that was held (test_a_stopped_foregrounds_read_on_another_thread_
    # is_answered): the console server is not handed the stopped job's
    # queued getc while the job still owns the console.
    image = build(stopped_job_init(), queued_reader(), console=True, ram_pages=120)
    session, guard = queued_session(image, harts, ["q", "rs"])
    assert_queued(guard)
    assert init_code(session) == ord("q") * 1000 + ord("r"), session[-2000:]


@HARTS
def test_a_queued_read_continued_in_the_foreground_gets_what_comes_after(harts):
    # init takes q and r, then gives the job the console back and
    # continues it: its getc, queued all along, is taken now and gets the
    # x typed after, once. init exits with q, r and the reader's code.
    after = f"""
        CALL_CONSOLE
        li    a2, CN_FOREGROUND
        mv    a3, s1
        sys
        li    a0, SYS_KILLPG
        mv    a1, s1
        li    a2, FOR_SELF
        li    a3, SIGCONT
        sys
        {wait_for("s1")}
        li    t0, 1000
        mul   t1, s4, t0
        add   t1, t1, s5
        mul   t1, t1, t0
        add   a1, t1, a1
        {EXIT}"""
    image = build(
        stopped_job_init(after=after),
        queued_reader(join=True),
        console=True,
        ram_pages=120,
    )
    session, guard = queued_session(image, harts, ["q", "r", "x"])
    assert_queued(guard)
    code = (ord("q") * 1000 + ord("r")) * 1000 + ord("x")
    assert init_code(session) == code, session[-2000:]


@HARTS
def test_a_queued_read_continued_in_the_background_gets_sigttin_not_input(harts):
    # init takes q and r and continues the job without the console: its
    # getc, taken now, is a background read, so its group is stopped with
    # SIGTTIN and the read takes nothing; the s typed after is init's.
    # init exits with q, r, s and the signal that stopped the job again.
    after = f"""
        li    a0, SYS_KILLPG
        mv    a1, s1
        li    a2, FOR_SELF
        li    a3, SIGCONT
        sys
        li    a0, SYS_WAITPID
        mv    a1, s1
        li    a2, WAIT_UNTRACED
        sys
        mv    s6, a1                   # s6: the signal that stopped it
        {GETC}
        mv    s7, a0
        li    a0, SYS_KILLPG
        mv    a1, s1
        li    a2, FOR_SELF
        li    a3, SIGKILL
        sys
        {wait_for("s1")}
        li    t0, 1000
        mul   t1, s4, t0
        add   t1, t1, s5
        mul   t1, t1, t0
        add   t1, t1, s7
        li    t0, 100
        mul   t1, t1, t0
        add   a1, t1, s6
        {EXIT}"""
    image = build(
        stopped_job_init(after=after),
        queued_reader(join=True),
        console=True,
        ram_pages=120,
    )
    session, guard = queued_session(image, harts, ["q", "r", "s"])
    assert_queued(guard)
    code = ((ord("q") * 1000 + ord("r")) * 1000 + ord("s")) * 100 + L["SIGTTIN"]
    assert init_code(session) == code, session[-2000:]
