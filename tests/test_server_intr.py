"""The pipe and console servers answer NOTE_INTR (docs/kernel.md,
Signals): a caller whose call they hold has a caught signal waiting, and
they answer the call as it stands. A read they hold has taken nothing, so
it answers E_INTR and nothing is lost; a pipe write held part-way answers
the count that went in, so the rest is written once, not twice. An
ignored signal tells no server, and the call goes on as if nothing came.

Each client catches SIGUSR1 (or SIGINT) with test_signals' handler c_h,
which counts its runs in c_hits. The server is process 1, so the first
child is process 2."""

import pytest

from tests.kernel import EXIT, wait_for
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
