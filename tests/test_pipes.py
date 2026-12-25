"""Pipes (tryst/piped, started by servers/piped/piped.s): PP_PIPE gives a
read end and a write end, as descriptors; a read waits for something to
read and gives 0 once no write end is left, a write waits until all of it
is in and fails with E_PIPE once no read end is left.
FD_NOINHERIT (tryst/kernel/desc.tst) keeps a descriptor out of children, as a
shell keeps a pipe's other end."""

import re
import shutil
import tempfile
from pathlib import Path

from tests import kernel
from tests.kernel import EXIT, ROOT, assemble_file, bin_disk, run_image, wait_for
from tests.test_files import report, said
from tools import fs, server

L = fs.L

PIPE = "CALL_PIPE\n        li    a2, PP_PIPE\n        sys"


def run(*args, **options):
    """kernel.run, with the pipe server built in and started first."""
    return kernel.run(*args, pipes=True, **options)


def sys(call: str, *args: int | str) -> str:
    regs = "".join(f"\n        li    a{i}, {a}" for i, a in enumerate(args, 1))
    return f"\n        li    a0, {call}{regs}\n        sys"


def io(call: str, fd: int, label: str, n: int) -> str:
    return f"""
        li    a0, {call}
        li    a1, {fd}
        la    a2, {label}
        li    a3, {n}
        sys"""


def test_what_goes_in_one_end_comes_out_the_other():
    program = report(
        PIPE,  # 0 the read end, 1 the write end
        io("SYS_WRITE", 1, "msg", 5),
        io("SYS_READ", 0, "buf", 3),  # what was asked for
        "lt a0, buf",
        io("SYS_READ", 0, "buf", 9),  # what is left
        "lt a0, buf + 1",
        io("SYS_WRITE", 1, "msg", 0),
        sys("SYS_CLOSE", 1),
        io("SYS_READ", 0, "buf", 9),  # no writer left: the end
        io("SYS_READ", 0, "buf", 9),
        data='msg: .string "abcde"\n',
    )
    assert said(run(program)) == [0, 5, 3, ord("a"), 2, ord("e"), 0, 0, 0, 0]


def test_the_wrong_end_and_a_reader_gone():
    program = report(
        PIPE,
        io("SYS_WRITE", 0, "buf", 1),  # the read end
        io("SYS_READ", 1, "buf", 1),  # the write end
        io("SYS_READ", 1, "buf", -1),  # which end comes before how much
        io("SYS_READ", 0, "buf", -1),
        sys("SYS_CLOSE", 0),
        io("SYS_WRITE", 1, "buf", 1),  # nobody can read it
    )
    assert said(run(program)) == [
        0,
        L["E_BADF"],
        L["E_BADF"],
        L["E_BADF"],
        L["E_INVAL"],
        0,
        L["E_PIPE"],
    ]


def test_closed_pipes_are_free_again():
    # More pipes, one after another, than the server has.
    step = PIPE + sys("SYS_CLOSE", 0) + sys("SYS_CLOSE", 1) + "\n        mv a0, zero"
    program = report(*[step] * (L["NHANDLE"] // 2 + 2), PIPE)
    result = run(program, max_steps=30_000_000)
    assert said(result) == [0] * (L["NHANDLE"] // 2 + 2) + [0]


def test_a_pipe_carries_more_than_it_holds_between_two_processes():
    # The child, holding only the write end as standard output, writes
    # 2000 trytes in one go; init reads them, 100 at a time, and sums
    # them, until the end comes when the child exits.
    n = 2000
    child = f"""
        .gp   USER_GP
        la    t0, cdata
        li    t1, {n}
1:      li    t2, 7
        rem   t2, t1, t2
        st    t2, 0(t0)
        addi  t0, t0, 1
        addi  t1, t1, -1
        bnez  t1, 1b
        {io("SYS_WRITE", "STDOUT", "cdata", n)}
        mv    a1, a0
        {EXIT}
cdata:  .zero {n}
"""
    init = f"""
        .gp   USER_GP
        {PIPE}                         # 0 the read end, 1 the write end:
        li    s0, 0                    # s0: the read end
        li    a0, SYS_FDFLAGS          # not for the child, whose standard
        li    a1, 0                    # output, 1, is the write end
        li    a2, FD_NOINHERIT
        sys
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s2, a0                   # s2: the child
        li    a0, SYS_CLOSE            # its only writer is the child
        li    a1, STDOUT
        sys
        li    s3, 0                    # s3: the sum
        li    s4, 0                    # s4: how many
1:      li    a0, SYS_READ
        mv    a1, s0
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
3:      {wait_for("s2")}
        mv    a1, s4                   # the count
        li    t0, 100000
        mul   a1, a1, t0
        add   a1, a1, s3               # and the sum
        {EXIT}
buf:    .zero 100
"""
    result = run(init, child)
    total = sum(i % 7 for i in range(1, n + 1))
    assert result.code_of(2) == n  # all of it, in one write
    assert result.code_of(0) == n * 100000 + total


def test_a_child_does_not_inherit_what_is_marked_and_dup2_unmarks():
    child = f"""
        .gp   USER_GP
        {io("SYS_WRITE", 3, "cmsg", 1)}
        mv    s1, a0
        {io("SYS_WRITE", 4, "cmsg", 1)}
        li    t0, 100
        mul   a1, s1, t0
        add   a1, a1, a0
        {EXIT}
cmsg:   .string "x"
"""
    init = report(
        PIPE,  # 0 and 1
        sys("SYS_DUP2", 1, 3),
        sys("SYS_DUP2", 1, 4),
        sys("SYS_FDFLAGS", 3, "FD_NOINHERIT"),
        sys("SYS_FDFLAGS", 4, 2),  # no such flag
        sys("SYS_FDFLAGS", 5, 0),  # nothing there
        sys("SYS_DUP2", 3, 5),  # the copy is inherited
        sys("SYS_FDFLAGS", 5, 0),
        "li a0, SYS_SPAWN\n        li a1, 1\n        sys\n        mv s1, a0\n"
        f"        {wait_for('s1')}\n        mv a0, a1",
    )
    assert said(run(init, child)) == [
        0,
        3,
        4,
        0,
        L["E_INVAL"],
        L["E_BADF"],
        5,
        0,
        100 * L["E_BADF"] + 1,
    ]


# The order the pipe server serves held calls in: by process number, not
# by arrival, since move_all (tryst/piped/lib.tst) walks the slots in
# order. Nothing promises it; these pin today's order, so a change to it is a
# decision. Process 2 waits for init's word (SYS_RECV) before it calls, and
# init waits until each is held, so the higher number is held first on any number
# of harts.
PINFO = """
        .align 1
pinfo:  .words PROCINFO / 3
"""
GO = "\n        li a0, SYS_RECV\n        sys"  # until init says go


def spawn(program: int, into: str) -> str:
    return (
        f"li a0, SYS_SPAWN\n        li a1, {program}\n        sys"
        f"\n        mv {into}, a0\n        mv a0, zero"
    )


def held(pid: str) -> str:
    """Wait until the pipe server holds process pid's call (data=PINFO)."""
    return f"""
1:      li    a0, SYS_YIELD
        sys
        li    a0, SYS_PROC
        mv    a1, {pid}
        la    a2, pinfo
        sys
        lw    t0, pinfo + PI_STATE
        li    t1, ST_REPLY
        bne   t0, t1, 1b
        mv    a0, zero"""


def go(pid: str) -> str:
    return f"li a0, SYS_SEND\n        mv a1, {pid}\n        li a2, 1\n        sys"


def test_two_readers_of_one_pipe_the_lower_process_first():
    # Process 3 is held reading first, process 2 after it; the first 5
    # trytes still go to 2, the next 5 to 3. Each exits with how many it
    # read, times 1000, and the first of them.
    def reader(late: bool) -> str:
        cbuf = f"cbuf{int(late)}"  # the programs share one symbol table
        return f"""
        .gp   USER_GP
        {GO if late else ""}
        {io("SYS_READ", 0, cbuf, 9)}
        li    t0, 1000
        mul   a1, a0, t0
        lt    t0, {cbuf}
        add   a1, a1, t0
        {EXIT}
{cbuf}: .zero 9
"""

    program = report(
        PIPE,
        sys("SYS_FDFLAGS", 1, "FD_NOINHERIT"),  # init is the only writer
        spawn(1, "s1"),  # process 2
        spawn(2, "s2"),  # process 3
        held("s2"),
        go("s1"),
        held("s1"),
        io("SYS_WRITE", 1, "msg", 5),
        io("SYS_WRITE", 1, "msg2", 5),
        f"{wait_for('s1')}\n        mv a0, a1",
        f"{wait_for('s2')}\n        mv a0, a1",
        data='msg: .string "abcde"\nmsg2: .string "vwxyz"\n' + PINFO,
    )
    result = run(program, reader(late=True), reader(late=False))
    assert said(result) == [
        *(0, 0, 0, 0, 0, 0, 0),
        *(5, 5, 5000 + ord("a"), 5000 + ord("v")),
    ]


def test_two_writers_past_the_room_the_lower_process_goes_ahead():
    # Process 3 writes 1000 trytes of 2 first: 729 go in, a chunk of up to
    # 243 a pass, and it is held for the rest. Process 2 then writes 1000
    # of 1 and is held too. As init reads, 243 at a time, each pass gives
    # the room to process 2 first, so its write goes in whole, between
    # process 3's first 729 and the 271 left, which follow it in what
    # process 2's last pass left (215) and then the rest. init prints
    # each run of one writer's trytes as the writer's value times 10000
    # plus its length.
    def writer(value: int, late: bool) -> str:
        return f"""
        .gp   USER_GP
        {GO if late else ""}
        {io("SYS_WRITE", 1, f"cdata{value}", 1000)}
        mv    a1, a0
        {EXIT}
cdata{value}: .tryte {", ".join([str(value)] * 1000)}
"""

    runs = f"""
        li    s5, 0                    # s5: the run's value
        li    s6, 0                    # s6: its length
1:      {io("SYS_READ", 0, "buf", 243)}
        blez  a0, 4f
        la    s7, buf                  # s7: the next tryte
        add   s8, s7, a0               # s8: past the last
2:      lt    s4, 0(s7)
        beq   s4, s5, 3f
        beqz  s6, 5f                   # a new run: print the last
        li    t0, 10000
        mul   a0, s5, t0
        add   a0, a0, s6
        call  putn
5:      mv    s5, s4
        li    s6, 0
3:      addi  s6, s6, 1
        addi  s7, s7, 1
        blt   s7, s8, 2b
        j     1b
4:      li    t0, 10000
        mul   a0, s5, t0
        add   a0, a0, s6"""
    program = report(
        PIPE,
        sys("SYS_FDFLAGS", 0, "FD_NOINHERIT"),  # init is the only reader
        spawn(1, "s1"),  # process 2
        spawn(2, "s2"),  # process 3
        held("s2"),
        go("s1"),
        held("s1"),
        sys("SYS_CLOSE", 1),  # the end once both have written
        runs,
        f"{wait_for('s1')}\n        mv a0, a1",
        f"{wait_for('s2')}\n        mv a0, a1",
        data=PINFO,
    )
    result = run(program, writer(1, late=True), writer(2, late=False))
    assert said(result) == [
        *(0, 0, 0, 0, 0, 0, 0, 0),
        *(20729, 11000, 20271, 1000, 1000),
    ]


NPROC = L["NPROC"]


def tell(pid: str, value: int) -> str:
    return f"li a0, SYS_SEND\n        mv a1, {pid}\n        li a2, {value}\n        sys"


def started(program: int, into: str, word: int) -> str:
    """Spawn program, tell it word, wait until the pipe server holds its
    call (data=PINFO), and leave its process number in a0."""
    return (
        spawn(program, into)
        + f"\n        {tell(into, word)}"
        + held(into)
        + f"\n        mv    a0, {into}"
    )


def test_held_calls_from_both_ends_of_the_table_in_process_order():
    # The order pins again, on two pipes at once, with the calls in slots
    # far apart: a reader of pipe A and a writer of pipe B in slots 241
    # and 242, held first, then another of each in 2 and 3. Short-lived
    # children (program 2) take slots 2 to 240 first, so that the table
    # wraps. The low reader gets A's first 5 trytes; the low writer takes
    # B's room as init drains it, between the high writer's first 729
    # and the rest. Program 1 is told 0 to read 9 from A (its 0), else to
    # write 1000 of that value to B (its 3).
    worker = f"""
        .gp   USER_GP
        li    a0, SYS_RECV
        sys
        bnez  a1, 2f
        {io("SYS_READ", 0, "wbuf", 9)}
        li    t0, 1000
        mul   a1, a0, t0
        lt    t0, wbuf
        add   a1, a1, t0
        {EXIT}
2:      la    t0, wbuf
        li    t1, 1000
3:      st    a1, 0(t0)
        addi  t0, t0, 1
        addi  t1, t1, -1
        bnez  t1, 3b
        {io("SYS_WRITE", 3, "wbuf", 1000)}
        mv    a1, a0
        {EXIT}
wbuf:   .zero 1000
"""
    fill = f"""
1:      li    a0, SYS_SPAWN
        li    a1, 2
        sys
        mv    s1, a0
        {wait_for("s1")}
        li    t0, NPROC - 3
        blt   s1, t0, 1b
        mv    a0, s1"""
    runs = f"""
        li    s5, 0
        li    s6, 0
1:      {io("SYS_READ", 2, "buf", 243)}
        blez  a0, 4f
        la    s7, buf
        add   s8, s7, a0
2:      lt    s0, 0(s7)                # s0: putn takes a1
        beq   s0, s5, 3f
        beqz  s6, 5f
        li    t0, 10000
        mul   a0, s5, t0
        add   a0, a0, s6
        call  putn
5:      mv    s5, s0
        li    s6, 0
3:      addi  s6, s6, 1
        addi  s7, s7, 1
        blt   s7, s8, 2b
        j     1b
4:      li    t0, 10000
        mul   a0, s5, t0
        add   a0, a0, s6"""
    program = report(
        fill,  # the last of them: 240
        PIPE,  # A: 0 and 1
        PIPE,  # B: 2 and 3
        sys("SYS_FDFLAGS", 1, "FD_NOINHERIT"),  # init alone writes A
        sys("SYS_FDFLAGS", 2, "FD_NOINHERIT"),  # and reads B
        started(1, "s1", 0),  # 241 reads A
        started(1, "s2", 2),  # 242 writes 2s to B: 729 go in
        started(1, "s3", 0),  # 2 reads A
        started(1, "s4", 1),  # 3 writes 1s to B: none go in yet
        io("SYS_WRITE", 1, "msg", 5),
        io("SYS_WRITE", 1, "msg2", 5),
        sys("SYS_CLOSE", 3),  # B ends once both writers have gone
        runs,
        *(f"{wait_for(s)}\n        mv a0, a1" for s in ("s1", "s2", "s3", "s4")),
        data='msg: .string "abcde"\nmsg2: .string "vwxyz"\n' + PINFO,
    )
    result = run(program, worker, max_steps=100_000_000)
    assert said(result) == [
        *(NPROC - 3, 0, 2, 0, 0),
        *(NPROC - 2, NPROC - 1, 2, 3),
        *(5, 5, 0),
        *(20729, 11000, 20271),
        *(5000 + ord("v"), 1000, 5000 + ord("a"), 1000),
    ]


def test_a_process_that_held_nothing_ending_leaves_held_calls_served():
    # The pipe server hears every process end, most of them processes
    # that never called it. Process 3 is held reading; 2, below it, and
    # 4, above it, end having held nothing, and 3's read is still served.
    reader = f"""
        .gp   USER_GP
        {io("SYS_READ", 0, "rbuf", 9)}
        li    t0, 1000
        mul   a1, a0, t0
        lt    t0, rbuf
        add   a1, a1, t0
        {EXIT}
rbuf:   .zero 9
"""
    program = report(
        PIPE,
        sys("SYS_FDFLAGS", 1, "FD_NOINHERIT"),
        spawn(2, "s2"),  # 2: ends at once
        spawn(1, "s1"),  # 3: reads
        held("s1"),
        f"{wait_for('s2')}\n        mv a0, s2",
        spawn(2, "s2"),  # 4: ends at once
        f"{wait_for('s2')}\n        mv a0, s2",
        io("SYS_WRITE", 1, "msg", 5),
        f"{wait_for('s1')}\n        mv a0, a1",
        data='msg: .string "abcde"\n' + PINFO,
    )
    result = run(program, reader)
    assert said(result) == [0, 0, 0, 0, 0, 2, 0, 4, 5, 5000 + ord("a")]


def test_a_call_held_outside_the_slots_last_served_is_served():
    # Processes 2, 3 and 4 each read 1 tryte from the descriptor init
    # names (its number plus 1; 0 to stop), and exit with what they read
    # as digits. 3 holds a read of A and 4 one of B; 4's is answered,
    # leaving 3 alone held, and then 4 holds another, above 3, and 2
    # one below it; both are served in process order. With 3 alone held
    # again, 2 holds one more below it, and is served too.
    driver = f"""
        .gp   USER_GP
        li    s1, 0
1:      li    a0, SYS_RECV
        sys
        beqz  a1, 2f
        addi  a1, a1, -1
        li    a0, SYS_READ
        la    a2, dbuf
        li    a3, 1
        sys
        li    t0, 10
        mul   s1, s1, t0
        lt    t0, dbuf
        add   s1, s1, t0
        j     1b
2:      mv    a1, s1
        {EXIT}
dbuf:   .zero 1
"""
    read_a, read_b = 1, 3

    def reads(pid: str, end: int) -> str:
        return f"{tell(pid, end)}{held(pid)}"

    program = report(
        PIPE,  # A: 0 and 1
        PIPE,  # B: 2 and 3
        spawn(1, "s2"),
        spawn(1, "s3"),
        spawn(1, "s4"),
        reads("s3", read_a),
        reads("s4", read_b),
        io("SYS_WRITE", 3, "t4", 1),  # 4 is answered: 3 alone is held
        reads("s4", read_b),  # above 3
        reads("s2", read_b),  # below 3
        io("SYS_WRITE", 3, "t56", 2),  # 5 to 2, then 6 to 4
        reads("s2", read_b),  # below 3, alone again
        io("SYS_WRITE", 3, "t8", 1),
        io("SYS_WRITE", 1, "t7", 1),
        *(
            f"{tell(s, 0)}\n        {wait_for(s)}\n        mv a0, a1"
            for s in ("s2", "s3", "s4")
        ),
        data="t4: .tryte 4\nt56: .tryte 5, 6\nt7: .tryte 7\nt8: .tryte 8\n" + PINFO,
    )
    result = run(program, driver)
    assert said(result) == [
        *(0, 2, 0, 0, 0, 0, 0),
        *(1, 0, 0, 2, 0, 1, 1),
        *(58, 7, 46),
    ]


# A failed read or write takes or adds nothing: a read whose copy to the
# caller fails leaves the trytes for the next read, and a write whose
# copy from the caller fails puts nothing it has not reported.
NOWHERE = "V_USER + 2 * PAGE"  # no page there: neither image nor stack
PAGE_END = "V_USER + 9841"  # the last tryte of the image's one page


def at(call: str, fd: int, address: str, n: int) -> str:
    """io, from or into an address rather than a label."""
    return f"""
        li    a0, {call}
        li    a1, {fd}
        li    a2, {address}
        li    a3, {n}
        sys"""


def test_a_read_that_cannot_copy_out_leaves_the_trytes():
    program = report(
        PIPE,
        io("SYS_WRITE", 1, "msg", 5),
        sys("SYS_CLOSE", 1),  # no writer left: what is held is all there is
        at("SYS_READ", 0, NOWHERE, 5),
        at("SYS_READ", 0, PAGE_END, 5),  # its first tryte is the caller's
        io("SYS_READ", 0, "buf", 9),
        "lt a0, buf + 4",
        data='msg: .string "abcde"\n',
    )
    assert said(run(program)) == [0, 5, 0, L["E_FAULT"], L["E_FAULT"], 5, ord("e")]


def test_a_read_round_the_ring_that_fails_in_its_second_part_leaves_it():
    # 727 in and out leave the pipe's start 2 trytes from the end of its
    # buffer, so the next 5 are 2 at the end and 3 at the start: two
    # copies out. The buffer is the caller's for the first 2 only.
    chunk = 243
    program = report(
        PIPE,
        io("SYS_WRITE", 1, "big", 727),
        *[io("SYS_READ", 0, "big", chunk)] * 2,
        io("SYS_READ", 0, "big", chunk),  # 241 of them
        io("SYS_WRITE", 1, "msg", 5),
        at("SYS_READ", 0, "V_USER + 9840", 5),
        io("SYS_READ", 0, "buf", 9),
        "lt a0, buf",
        "lt a0, buf + 4",
        data='msg: .string "abcde"\nbig: .zero 729\n',
    )
    assert said(run(program)) == [
        *(0, 727, chunk, chunk, 241, 5),
        *(L["E_FAULT"], 5, ord("a"), ord("e")),
    ]


def test_a_held_reader_killed_before_it_is_answered_leaves_the_trytes():
    # The child is held reading the empty pipe; init kills it and writes
    # 5. Killed, the child is ready to go but not yet gone, and the run
    # queue is first come, first served: closing a second pipe's read end
    # first (NOTE_CLOSED) puts the pipe server ahead of the child, so the
    # server has no NOTE_ENDED yet and still holds the child's read when
    # the write comes. The copy to it fails (E_NOPROC), and the 5 stay
    # for init. That path is exercised only on one hart, and only while
    # the run queue is first come, first served; on three harts, or with
    # another order, the server hears NOTE_ENDED first, and the test
    # passes without exercising it. The next test has a kill after the
    # copy but before the answer.
    child = f"""
        .gp   USER_GP
        {io("SYS_READ", 0, "cbuf", 5)}
        mv    a1, a0
        {EXIT}
cbuf:   .zero 5
"""
    program = report(
        PIPE,  # 0 the read end, 1 the write end, the child's 0 too
        PIPE + "\n        mv a0, zero",  # 2 and 3, init's alone
        sys("SYS_FDFLAGS", 1, "FD_NOINHERIT"),
        sys("SYS_FDFLAGS", 2, "FD_NOINHERIT"),
        sys("SYS_FDFLAGS", 3, "FD_NOINHERIT"),
        spawn(1, "s1"),
        held("s1"),
        sys("SYS_CLOSE", 2),  # the server is roused, and queued
        "li a0, SYS_KILL\n        mv a1, s1\n        li a2, FOR_SELF"
        "\n        li a3, SIGKILL\n        sys",  # then the child
        io("SYS_WRITE", 1, "msg", 5),
        sys("SYS_CLOSE", 1),
        io("SYS_READ", 0, "buf", 9),
        "lt a0, buf",
        f"{wait_for('s1')}\n        mv a0, zero",
        data='msg: .string "abcde"\n' + PINFO,
    )
    result = run(program, child)
    assert said(result) == [*(0,) * 9, 5, 0, 5, ord("a"), 0]


# Nothing lands a kill while the pipe server is at work on a call, so these
# run one that kills its caller there, as tests/test_net.py does with the
# network server.
KILL = """
fn kill(who: Word) {
    // SAFETY: the call names no memory.
    unsafe { builtin::sys(layout::SYS_KILL, who, layout::KILL_ANY, layout::SIGKILL) };
}
"""


def piped_with(old: str, new: str) -> str:
    """The pipe server with new for old, which may call kill(who)."""
    where = Path(tempfile.mkdtemp(dir=kernel._WORK))
    for part in ("piped", "trysrv"):
        shutil.copytree(ROOT / "tryst" / part, where / "tryst" / part)
    lib = where / "tryst" / "piped" / "lib.tst"
    text = lib.read_text()
    assert text.count(old) == 1, "tryst/piped/lib.tst has changed"
    lib.write_text(text.replace(old, new) + KILL)
    # piped.s includes the section beside it.
    server.build("piped", where / "piped-tryst.s", root=where)
    return str(shutil.copy(ROOT / "servers" / "piped" / "piped.s", where / "piped.s"))


def test_a_caller_killed_between_its_two_descriptors_leaves_no_pipe_in_use(monkeypatch):
    # As many children as there are pipes ask for one, and each has its
    # read end when it is killed. Nobody will write to such a pipe: it is
    # free once the read end closes with the child, and init gets one.
    fill = "let failed = sys::fill(who, write_end, 2 * k + 1);"
    piped = piped_with(fill, "if who != 0 { kill(who); }\n        " + fill)
    monkeypatch.setitem(kernel.SERVERS, "pipe", piped)
    child = f"""
        .gp   USER_GP
        {PIPE}
        li    a1, 0
        {EXIT}
"""
    children = f"""
        li    s2, NHANDLE / 2
        li    s3, 0                    # s3: how many were killed
1:      {spawn(1, "s1")}
        {wait_for("s1")}
        li    t0, SIGKILL
        bne   a1, t0, 2f
        addi  s3, s3, 1
2:      addi  s2, s2, -1
        bnez  s2, 1b
        mv    a0, s3"""
    result = run(report(children, PIPE), child, max_steps=100_000_000)
    assert said(result) == [L["NHANDLE"] // 2, 0]


def test_a_reader_killed_between_copy_and_answer_leaves_the_trytes(monkeypatch):
    # The read happens when its answer arrives, so the child, killed before
    # that, has taken nothing, and init (process 0) reads the 5.
    answer = "} else if answer(who, inout call, n) == 0 {"
    killing = (
        "} else if { if who != 0 { kill(who); } answer(who, inout call, n) } == 0 {"
    )
    monkeypatch.setitem(kernel.SERVERS, "pipe", piped_with(answer, killing))
    child = f"""
        .gp   USER_GP
        {io("SYS_READ", 0, "cbuf", 5)}
        li    a1, 0
        {EXIT}
cbuf:   .zero 5
"""
    program = report(
        PIPE,
        spawn(1, "s1"),
        held("s1"),
        io("SYS_WRITE", 1, "msg", 5),
        f"{wait_for('s1')}\n        mv a0, a1",  # killed: not 0
        io("SYS_READ", 0, "buf", 9),
        "lt a0, buf",
        data='msg: .string "abcde"\n' + PINFO,
    )
    result = run(program, child)
    assert said(result) == [0, 0, 0, 5, L["SIGKILL"], 5, ord("a")]


def test_a_write_that_cannot_copy_in_adds_nothing():
    program = report(
        PIPE,
        at("SYS_WRITE", 1, NOWHERE, 5),
        at("SYS_WRITE", 1, PAGE_END, 5),  # its first tryte is the caller's
        sys("SYS_CLOSE", 1),
        io("SYS_READ", 0, "buf", 9),  # nothing went in: the end
    )
    assert said(run(program)) == [0, L["E_FAULT"], L["E_FAULT"], 0, 0]


def test_a_write_round_the_ring_that_fails_in_its_second_part_adds_nothing():
    # The free part starts 2 trytes from the end of the pipe's buffer, as
    # in the read's test, and the caller has the first 2 only.
    chunk = 243
    program = report(
        PIPE,
        io("SYS_WRITE", 1, "big", 727),
        *[io("SYS_READ", 0, "big", chunk)] * 3,
        at("SYS_WRITE", 1, "V_USER + 9840", 5),
        sys("SYS_CLOSE", 1),
        io("SYS_READ", 0, "buf", 9),  # nothing went in: the end
        data="big: .zero 729\n",
    )
    assert said(run(program)) == [0, 727, chunk, chunk, 241, L["E_FAULT"], 0, 0]


def test_a_write_whose_buffer_fails_part_way_says_how_much_went_in():
    # 300 trytes ending 49 past the page: the first copy in, 243, is the
    # caller's, the second is not. The write says it put 243, and those
    # are what come out.
    program = report(
        PIPE,
        at("SYS_WRITE", 1, "V_USER + 9842 - 251", 300),
        sys("SYS_CLOSE", 1),
        io("SYS_READ", 0, "buf", 300),
        io("SYS_READ", 0, "buf", 300),
    )
    assert said(run(program)) == [0, 243, 0, 243, 0]


def sigpipe_writer(*sizes: int) -> str:
    """Program 1: catch SIGPIPE, counting it, then write each size from
    the write end it inherits (1), then 1 more; exit with the first
    write's answer times 1000, the signals caught times 10, and 1 if the
    last write was E_PIPE. The last write is the next one after the
    reader goes: by then the pipe has no reader at all."""
    writes = "".join(
        f"""
        {io("SYS_WRITE", 1, "wdata", n)}"""
        + ("\n        sw    a0, w_first" if i == 0 else "")
        for i, n in enumerate(sizes)
    )
    return f"""
        .gp   USER_GP
        li    a0, SYS_SIGACTION
        li    a1, SIGPIPE
        li    a2, SIG_CATCH
        la    a3, w_h
        sys
        {writes}
        {io("SYS_WRITE", 1, "wdata", 1)}
        li    t2, 0                    # t2: 1 if it was E_PIPE
        li    t0, E_PIPE
        bne   a0, t0, 1f
        li    t2, 1
1:
        lw    t0, w_first
        li    t1, 1000
        mul   a1, t0, t1
        lw    t0, w_hits
        li    t1, 10
        mul   t0, t0, t1
        add   a1, a1, t0
        add   a1, a1, t2
        {EXIT}
w_h:    lw    t0, w_hits
        addi  t0, t0, 1
        sw    t0, w_hits
        li    a0, SYS_SIGRETURN
        sys
        .align 1
w_first: .word 0
w_hits: .word 0
wdata:  .zero 1000
"""


def test_a_write_with_some_in_when_the_reader_goes_says_how_much():
    # 1000 trytes: 729 go in and the writer is held for the rest; then
    # the last reader goes. The write answers 729, and SIGPIPE comes as
    # well; the next write is E_PIPE, with SIGPIPE again.
    program = report(
        PIPE,
        sys("SYS_FDFLAGS", 0, "FD_NOINHERIT"),  # init is the only reader
        spawn(1, "s1"),
        held("s1"),
        sys("SYS_CLOSE", 0),
        f"{wait_for('s1')}\n        mv a0, a1",
        data=PINFO,
    )
    result = run(program, sigpipe_writer(1000))
    assert said(result) == [0, 0, 0, 0, 0, 729 * 1000 + 2 * 10 + 1]


def test_a_write_with_none_in_when_the_reader_goes_is_e_pipe():
    # init fills the pipe first, so the writer's 5 wait with none of it
    # in; then the last reader goes. That write is E_PIPE, as is the
    # next, each with SIGPIPE.
    program = report(
        PIPE,
        sys("SYS_FDFLAGS", 0, "FD_NOINHERIT"),
        io("SYS_WRITE", 1, "full", 729),
        spawn(1, "s1"),
        held("s1"),
        sys("SYS_CLOSE", 0),
        f"{wait_for('s1')}\n        mv a0, a1",
        data=PINFO + "full: .zero 729\n",
    )
    result = run(program, sigpipe_writer(5))
    assert said(result) == [0, 0, 729, 0, 0, 0, L["E_PIPE"] * 1000 + 2 * 10 + 1]


# A writer whose reader goes gets SIGPIPE, by its process number: a call
# the pipe server keeps once it is over would send it to whoever has the
# number then. Each program that must not get one waits for init's word and
# exits with it.
EXIT_AS_TOLD = f"""{GO}
        {EXIT}
"""


def test_a_writer_already_answered_gets_no_sigpipe():
    # 2 and 4 are held reading A, so that the server looks in 3's slot as
    # well. 3 writes 1000 to B, which init reads, and then B's reader goes.
    worker = f"""
        .gp   USER_GP{GO}
        bnez  a1, 2f
        {io("SYS_READ", 0, "wbuf", 1)}
        mv    a1, a0
        {EXIT}
2:      {io("SYS_WRITE", 3, "wbuf", 1000)}
        {EXIT_AS_TOLD}
wbuf:   .zero 1000
"""
    program = report(
        PIPE,  # A: 0 and 1
        PIPE,  # B: 2 and 3
        sys("SYS_FDFLAGS", 2, "FD_NOINHERIT"),  # init alone reads B
        started(1, "s1", 0),
        started(1, "s2", 3),
        started(1, "s3", 0),
        *[io("SYS_READ", 2, "big", 243)] * 5,
        sys("SYS_CLOSE", 2),
        io("SYS_WRITE", 1, "big", 2),  # after the close: 1 for each reader
        *(f"{wait_for(s)}\n        mv a0, a1" for s in ("s1", "s3")),
        tell("s2", 7),
        f"{wait_for('s2')}\n        mv a0, a1",
        data="big: .zero 243\n" + PINFO,
    )
    result = run(program, worker)
    assert said(result) == [
        *(0, 2, 0, 2, 3, 4),
        *(243, 243, 243, 243, 28, 0, 2),
        *(1, 1, 0, 7),
    ]


def test_a_writer_cut_short_by_a_signal_gets_no_sigpipe():
    # Its write is answered with what went in, by the caught signal; then
    # the pipe's reader goes.
    writer = f"""
        .gp   USER_GP
        li    a0, SYS_SIGACTION
        li    a1, SIGINT
        li    a2, SIG_CATCH
        la    a3, h
        sys
        {io("SYS_WRITE", 1, "wbuf", 1000)}
        {EXIT_AS_TOLD}
h:      li    a0, SYS_SIGRETURN
        sys
        .align 1
wbuf:   .zero 1000
"""
    program = report(
        PIPE,
        sys("SYS_FDFLAGS", 0, "FD_NOINHERIT"),  # init is the only reader
        spawn(1, "s1"),
        held("s1"),
        "li a0, SYS_KILL\n        mv a1, s1\n        li a2, FOR_SELF"
        "\n        li a3, SIGINT\n        sys",
        held("s1").replace("ST_REPLY", "ST_RECV"),  # its write is answered
        sys("SYS_CLOSE", 0),
        io("SYS_WRITE", 1, "buf", 0),  # after the close
        tell("s1", 7),
        f"{wait_for('s1')}\n        mv a0, a1",
        data=PINFO,
    )
    assert said(run(program, writer)) == [
        *(0, 0, 0, 0, L["KILL_CAUGHT"], 0, 0, 0, 0, 7)
    ]


def test_a_process_with_a_dead_writers_number_gets_no_sigpipe():
    # 2 is killed while its write is held; processes come and go until one
    # has its number, and then the pipe's reader goes.
    writer = f"""
        .gp   USER_GP
        {io("SYS_WRITE", 1, "wbuf", 1000)}
        li    a1, 0
        {EXIT}
wbuf:   .zero 1000
"""
    again = f"""
1:      {spawn(2, "s2")}
        beq   s2, s1, 2f
        {tell("s2", 0)}
        {wait_for("s2")}
        j     1b
2:      mv    a0, s2"""
    program = report(
        PIPE,
        sys("SYS_FDFLAGS", 0, "FD_NOINHERIT"),  # init is the only reader
        spawn(1, "s1"),
        held("s1"),
        "li a0, SYS_KILL\n        mv a1, s1\n        li a2, FOR_SELF"
        "\n        li a3, SIGKILL\n        sys",
        f"{wait_for('s1')}\n        mv a0, s1",
        again,
        sys("SYS_CLOSE", 0),
        io("SYS_WRITE", 1, "buf", 0),  # after the close
        tell("s2", 7),
        f"{wait_for('s2')}\n        mv a0, a1",
        data=PINFO,
    )
    result = run(program, writer, EXIT_AS_TOLD, max_steps=100_000_000)
    assert said(result) == [0, 0, 0, 0, 0, 2, 2, 0, 0, 0, 7]


# --- a pipe for a caller with no descriptor to spare ------------------------


def fill_to(last: int) -> str:
    """Copy descriptor 0 into 2 to last: a0 = last + 1."""
    return f"""
        li    s1, 2
1:      li    a0, SYS_DUP2
        li    a1, 0
        mv    a2, s1
        sys
        addi  s1, s1, 1
        li    t0, {last}
        ble   s1, t0, 1b
        mv    a0, s1"""


def through(w: int, r: int) -> list[str]:
    """Write 3 trytes on descriptor w and read them back from r."""
    return [io("SYS_WRITE", w, "msg", 3), io("SYS_READ", r, "buf", 9)]


# A pipe() as trystd's makes it, with w3 0: the reply's a1 was once the
# caller's own, and trystd closed it.
PIPE0 = "CALL_PIPE\n        li    a2, PP_PIPE\n        li    a3, 0\n        sys"


def test_a_pipe_with_no_descriptor_free_gives_nothing_and_takes_no_pipe():
    last = L["NDESC"] - 1
    program = report(
        PIPE,  # 0 and 1
        fill_to(last),
        PIPE0,
        *through(1, 0),  # 0 is still the read end
        sys("SYS_CLOSE", last - 1),
        sys("SYS_CLOSE", last),
        PIPE + "\n        mv    s2, a1",
        "        mv    a0, s2",
        *through(last, last - 1),
        data='msg: .string "abc"\n',
    )
    assert said(run(program)) == [
        0,
        L["NDESC"],
        L["E_MFILE"],
        3,
        3,
        0,
        0,
        last - 1,
        last,
        3,
        3,
    ]


def test_a_pipe_with_one_descriptor_free_gives_neither_end():
    # The read end has a descriptor and the write end none: neither is
    # given, and the one free stays free.
    last = L["NDESC"] - 1
    program = report(
        PIPE,
        fill_to(last - 1),
        PIPE0,
        sys("SYS_FDFLAGS", last, 0),  # not given
        sys("SYS_FDFLAGS", 0, 0),  # 0 untouched
        *through(1, 0),
        sys("SYS_CLOSE", last - 1),
        PIPE + "\n        mv    s2, a1",
        "        mv    a0, s2",
        *through(last, last - 1),
        data='msg: .string "abc"\n',
    )
    assert said(run(program)) == [
        0,
        last,
        L["E_MFILE"],
        L["E_BADF"],
        0,
        3,
        3,
        0,
        last - 1,
        last,
        3,
        3,
    ]


# One more pipe() call than there are pipes, as trystd makes them: a0 = how
# many were E_MFILE.
MANY_PIPE0 = """
        li    s6, NHANDLE / 2 + 1
        li    s7, 0
7:      CALL_PIPE
        li    a2, PP_PIPE
        li    a3, 0
        sys
        li    t0, E_MFILE
        bne   a0, t0, 9f
        addi  s7, s7, 1
9:      addi  s6, s6, -1
        bnez  s6, 7b
        mv    a0, s7"""


def test_failed_pipes_take_no_pipe_however_many_with_none_free():
    # More failed calls than there are pipes: had each taken one, the
    # last calls and the pipe after them would be E_NOSPC.
    last = L["NDESC"] - 1
    program = report(
        PIPE,
        fill_to(last),
        MANY_PIPE0,
        sys("SYS_CLOSE", last - 1),
        sys("SYS_CLOSE", last),
        PIPE + "\n        mv    s2, a1",
        "        mv    a0, s2",
    )
    assert said(run(program)) == [
        *(0, L["NDESC"], L["NHANDLE"] // 2 + 1, 0, 0),
        *(last - 1, last),
    ]


def test_failed_pipes_take_no_pipe_however_many_with_one_free():
    last = L["NDESC"] - 1
    program = report(
        PIPE,
        fill_to(last - 1),
        MANY_PIPE0,
        sys("SYS_CLOSE", last - 1),
        PIPE + "\n        mv    s2, a1",
        "        mv    a0, s2",
    )
    assert said(run(program)) == [0, last, L["NHANDLE"] // 2 + 1, 0, last - 1, last]


def test_trystd_pipe_with_every_descriptor_in_use_fails_and_keeps_stdin():
    # rpipe fills its table, asks for a pipe, then closes two and asks again.
    shell = assemble_file(ROOT / "shell.s")
    disk = bin_disk(programs=(ROOT / "tests" / "rpipe.rs",))
    result = run_image(shell, input="rpipe\n", disk=disk, max_steps=100_000_000)
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    last = L["NDESC"] - 1
    assert f"full true stdin true then {last - 1} {last}\n" in out, out
