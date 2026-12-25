"""Descriptors (tryst/kernel/desc.tst): read and write on a number become calls to
the server behind it, and children inherit them. Only a server puts one
in a table (give), for a process whose call it holds, and it hears when
the last descriptor naming a handle of its goes. The console server
gives CONSOLE_HANDLE at CN_OPEN; in these builds it is process 1."""

import pytest

from tests import kernel
from tests.kernel import EXIT, exit_with, wait_for
from tests.test_files import report, said
from tools import fs

L = fs.L

# Open the console as descriptor 0, once its server is there, and make 1
# and 2 copies, as the shell does.
CONSOLE_FDS = """
        li    a0, SYS_LOOKUP
        la    a1, con_name
        li    a2, LOOKUP_WAIT
        sys
        mv    s8, a0                   # s8: the console server
        li    a0, SYS_CALL
        mv    a1, s8
        li    a2, CN_OPEN
        sys
        li    a0, SYS_DUP2
        li    a1, STDIN
        li    a2, STDOUT
        sys
        li    a0, SYS_DUP2
        li    a1, STDIN
        li    a2, STDERR
        sys
"""
CON_NAME = 'con_name: .string "console"\n'


def run(*args, **options):
    """kernel.run, with the console server built in and started first."""
    return kernel.run(*args, console=True, **options)


def write(fd: int | str, label: str, n: int) -> str:
    return f"""
        li    a0, SYS_WRITE
        li    a1, {fd}
        la    a2, {label}
        li    a3, {n}
        sys"""


def read(fd: int | str, to: str, n: int) -> str:
    load = "la" if str(to).isidentifier() else "li"
    return f"""
        li    a0, SYS_READ
        li    a1, {fd}
        {load}    a2, {to}
        li    a3, {n}
        sys"""


def sys(call: str, *args: int | str) -> str:
    regs = "".join(f"\n        li    a{i}, {a}" for i, a in enumerate(args, 1))
    return f"""
        li    a0, {call}{regs}
        sys"""


def test_a_process_starts_with_no_descriptors():
    program = report(
        write("STDOUT", "buf", 1),
        read("STDIN", "buf", 1),
        sys("SYS_CLOSE", 0),
        sys("SYS_CLOSE", -1),
        sys("SYS_CLOSE", "NDESC"),
        sys("SYS_DUP2", 0, 1),
        sys("SYS_IOCALL", 0, "IO_LSEEK", 0, 0),
        sys("SYS_IOCALL", 0, 0, 0, 0),  # not an IO_ operation
        sys("SYS_IOCALL", 0, "IO_FIRST - 1", 0, 0),
    )
    assert said(kernel.run(program)) == [
        L["E_BADF"],
        L["E_BADF"],
        L["E_BADF"],
        L["E_BADF"],
        L["E_BADF"],
        L["E_BADF"],
        L["E_BADF"],
        L["E_INVAL"],
        L["E_INVAL"],
    ]


def test_open_gives_the_lowest_free_and_dup2_copies():
    program = report(
        "li a0, SYS_LOOKUP\n        la a1, con_name\n        li a2, LOOKUP_WAIT\n"
        "        sys\n        mv s8, a0",
        "li a0, SYS_CALL\n        mv a1, s8\n        li a2, CN_OPEN\n        sys",
        "li a0, SYS_CALL\n        mv a1, s8\n        li a2, CN_OPEN\n        sys",
        sys("SYS_DUP2", 0, 5),
        sys("SYS_DUP2", 0, 0),  # onto itself: nothing changes
        sys("SYS_DUP2", 0, "NDESC"),
        sys("SYS_DUP2", 4, 0),  # 4 names nothing
        sys("SYS_CLOSE", 0),
        "li a0, SYS_CALL\n        mv a1, s8\n        li a2, CN_OPEN\n        sys",
        write(5, "msg", 3),
        data=CON_NAME + 'msg: .string "hi\\n"\n',
    )
    result = run(program)
    assert said(result)[1:] == [0, 1, 5, 0, L["E_BADF"], L["E_BADF"], 0, 0, 3]
    assert "hi\n" in result.console


def test_only_the_server_whose_call_it_is_can_give():
    program = report(
        sys("SYS_GIVE", 1, -1),
        sys("SYS_GIVE", 1, "NHANDLE"),
        sys("SYS_GIVE", 1, 0),  # process 1 is not waiting for init's reply
        sys("SYS_GIVE", 0, 0),
    )
    assert said(kernel.run(program)) == [
        L["E_INVAL"],
        L["E_INVAL"],
        L["E_NOPROC"],
        L["E_NOPROC"],
    ]


def test_a_call_cannot_pretend_to_come_from_a_descriptor():
    # IO_ operations reach a server only from descriptors it gave, so
    # the handle in one is one it gave: SYS_CALL refuses them.
    program = report(
        "li a0, SYS_LOOKUP\n        la a1, con_name\n        li a2, LOOKUP_WAIT\n"
        "        sys\n        mv s8, a0",
        "li a0, SYS_CALL\n        mv a1, s8\n        li a2, IO_WRITE\n"
        "        li a3, CONSOLE_HANDLE\n        la a4, con_name\n"
        "        li a5, 3\n        sys",
        data=CON_NAME,
    )
    assert said(run(program))[1:] == [L["E_INVAL"]]


# A server, program 1: it gives handle 5 to its first caller, answers its
# second call with the operation it got, or ends with 999 if a notice came
# first; then ends with 100 * the next notice's kind + its handle.
GIVER = f"""
        li    a0, SYS_RECEIVE
        sys
        mv    s0, a0
        li    a0, SYS_GIVE
        mv    a1, s0
        li    a2, 5
        sys
        mv    a2, a0
        li    a0, SYS_REPLY
        mv    a1, s0
        sys
1:      li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        bne   a0, t0, 2f
        li    t0, NOTE_ENDED           # a client ending: not what it waits for
        beq   a1, t0, 1b
        li    t0, 100
        mul   a1, a1, t0
        add   a1, a1, a2
        bnez  s1, 3f
        li    a1, 999                  # a notice before the second call
3:      {EXIT}
2:      mv    a2, a1
        li    a0, SYS_REPLY
        mv    a1, s0
        sys
        li    s1, 1
        j     1b
"""


def call_giver(op: int) -> str:
    return f"""
        li    a0, SYS_CALL
        li    a1, 1
        li    a2, {op}
        sys"""


def test_the_server_hears_when_the_last_descriptor_for_a_handle_goes():
    init = report(
        sys("SYS_SPAWN", 1),
        call_giver(0),  # the server gives descriptor 0
        sys("SYS_DUP2", 0, 3),
        sys("SYS_CLOSE", 0),  # 3 still names the handle: no notice
        call_giver(7),
        sys("SYS_CLOSE", 3),
        "li s1, 1\n" + wait_for("s1") + "\n        mv a0, a1",
        write(3, "buf", 1),
    )
    assert said(kernel.run(init, GIVER)) == [
        1,
        0,
        3,
        0,
        7,
        0,
        100 * L["NOTE_CLOSED"] + 5,
        L["E_BADF"],
    ]


def test_a_handle_closes_when_its_holder_ends():
    # Program 2 takes the handle and ends with it: the server hears.
    client = f"""
        {call_giver(0)}
        {call_giver(7)}
        {EXIT}
"""
    init = report(
        sys("SYS_SPAWN", 1),
        sys("SYS_SPAWN", 2),
        "li s1, 1\n" + wait_for("s1") + "\n        mv a0, a1",
    )
    assert said(kernel.run(init, GIVER, client)) == [1, 2, 100 * L["NOTE_CLOSED"] + 5]


def test_a_server_that_ends_takes_its_handles_with_it():
    init = report(
        sys("SYS_SPAWN", 1),
        call_giver(0),
        call_giver(7),
        sys("SYS_KILL", 1, "FOR_SELF", "SIGKILL"),
        "li s1, 1\n" + wait_for("s1"),
        write(0, "buf", 1),  # not E_NOPROC: the descriptor is gone
        sys("SYS_CLOSE", 0),
    )
    assert said(kernel.run(init, GIVER)) == [
        1,
        0,
        7,
        0,
        L["WAIT_KILLED"],
        L["E_BADF"],
        L["E_BADF"],
    ]


def test_write_on_standard_output_reaches_the_console():
    program = report(
        CONSOLE_FDS + write("STDOUT", "msg", 6),
        write("STDERR", "err", 4),
        data=CON_NAME + 'msg: .string "hello\\n"\nerr: .string "err\\n"\n',
    )
    result = run(program)
    assert "hello\n" in result.console and "err\n" in result.console
    assert said(result) == [6, 4]


def test_read_on_standard_input_gives_what_was_typed_then_0():
    # Echo standard input to standard output until read says 0, then exit
    # with how many code points came.
    init = f"""
        {CONSOLE_FDS}
        li    s0, 0
1:      {read("STDIN", "buf", 10)}
        blez  a0, 2f
        add   s0, s0, a0
        mv    a3, a0
        li    a0, SYS_WRITE
        li    a1, STDOUT
        la    a2, buf
        sys
        j     1b
2:      {exit_with("s0")}
buf:    .zero 10
{CON_NAME}
"""
    result = run(init, input="balanced\nternary\n")
    assert "balanced\nternary\n" in result.console
    assert result.code_of(0) == len("balanced\nternary\n")


def test_what_a_console_read_refuses():
    program = report(
        CONSOLE_FDS + read("STDIN", "buf", 0),  # nothing asked: 0 at once
        read("STDIN", "buf", -1),
        read("STDIN", 0, 1),  # not its memory: the code point stays
        read("STDIN", "buf", 1),
        "lt a0, buf",
        data=CON_NAME,
    )
    assert said(run(program, input="x")) == [
        0,
        L["E_INVAL"],
        L["E_FAULT"],
        1,
        ord("x"),
    ]


def test_a_console_read_at_the_end_of_input_does_not_look_at_the_buffer():
    program = report(CONSOLE_FDS + read("STDIN", 0, 1), data=CON_NAME)
    assert said(run(program)) == [0]


def test_a_console_read_of_nothing_does_not_wait_for_input():
    # Nothing is typed, and the console stays open (the debugger's does).
    program = report(CONSOLE_FDS + read("STDIN", "buf", 0), data=CON_NAME)
    session = kernel.debug_session(kernel.build(program, console=True), "step 300000\n")
    assert "process 0 exited with code 0" in session, session


def test_children_inherit_descriptors_and_closing_one_is_the_holders_own():
    # Program 1, started after init points its descriptors at the console,
    # writes on standard output and then closes it; init's stays open.
    child = f"""
        {write("STDOUT", "cmsg", 6)}
        mv    s1, a0
        li    a0, SYS_CLOSE
        li    a1, STDOUT
        sys
        {write("STDOUT", "cmsg", 6)}
        li    t0, 100
        mul   a1, s1, t0
        add   a1, a1, a0               # 100 * the first + the second
        {EXIT}
cmsg:   .string "child\\n"
"""
    init = f"""
        {CONSOLE_FDS}
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        {wait_for("s1")}
        mv    s2, a1
        {write("STDOUT", "imsg", 5)}
        li    t0, 100
        mul   a1, s2, t0
        add   a1, a1, a0
        {EXIT}
imsg:   .string "init\\n"
{CON_NAME}
"""
    result = run(init, child)
    assert "child\n" in result.console and "init\n" in result.console
    assert result.code_of(2) == 600 + L["E_BADF"]
    assert result.code_of(0) == (600 + L["E_BADF"]) * 100 + 5


# --- reserve and fill ----------------------------------------------------------

# A server, program 1, whose calls each do one thing with reserve and
# fill. It holds up to two calls without answering them (R_HOLD), the
# first in s2 (caller) and s3 (the slot reserved for it), the second in
# s4 and s5, a slot of E_BADF meaning none; s6 counts the NOTE_CLOSED
# notices it got and s7 is the last one's handle. A descriptor call is
# answered with its handle, so a caller can tell which handle a
# descriptor names.
R_GIVE = 1  # give(caller, w2): answers what give gave
R_HOLD = 2  # reserve for the caller and hold its call; answers only a failure
R_PEEK = 3  # the slot of held call w2 (0 or 1), E_BADF while there is none
R_FILL = 4  # fill held call w2's slot with handle w3 and answer it, then us
R_DROP = 5  # answer held call w2 with 77, its slot not filled; then us, 0
R_CROSS = 6  # fill held call w2's slot for held call w3's thread, handle w4
R_CLOSED = 7  # the NOTE_CLOSED count and the last one's handle
R_SLEEPFILL = 8  # reserve for the caller, sleep w3 ticks, fill with handle w2:
#                  answers the fill's result and the slot reserved
R_FILLFOR = 9  # fill(w2, w3, w4) as it stands: answers its result
R_RES2 = 10  # reserve twice, give handle 7: answers all three, fills nothing

RESERVER = f"""
        li    s3, E_BADF
        li    s5, E_BADF
        li    s6, 0
r_loop: li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        bne   a0, t0, 1f
        li    t0, NOTE_CLOSED
        bne   a1, t0, r_loop
        addi  s6, s6, 1
        mv    s7, a2
        j     r_loop
1:      mv    s0, a0
        bltz  a1, r_io
        li    t0, {R_GIVE}
        beq   a1, t0, r_give
        li    t0, {R_HOLD}
        beq   a1, t0, r_hold
        li    t0, {R_PEEK}
        beq   a1, t0, r_peek
        li    t0, {R_FILL}
        beq   a1, t0, r_fill
        li    t0, {R_DROP}
        beq   a1, t0, r_fill
        li    t0, {R_CROSS}
        beq   a1, t0, r_cross
        li    t0, {R_CLOSED}
        beq   a1, t0, r_closed
        li    t0, {R_SLEEPFILL}
        beq   a1, t0, r_sleep
        li    t0, {R_FILLFOR}
        beq   a1, t0, r_for
        li    t0, {R_RES2}
        beq   a1, t0, r_res2
        li    a0, E_INVAL
        j     r_ans
r_io:   mv    a0, a2                   # its handle
r_ans:  mv    a2, a0                   # answer the caller with a0
        li    a0, SYS_REPLY
        mv    a1, s0
        sys
        j     r_loop
r_give: li    a0, SYS_GIVE
        mv    a1, s0
        sys
        j     r_ans
r_hold: li    a0, SYS_RESERVE
        mv    a1, s0
        sys
        bltz  a0, r_ans
        bgez  s3, 2f
        mv    s2, s0
        mv    s3, a0
        j     r_loop
2:      mv    s4, s0
        mv    s5, a0
        j     r_loop
r_peek: mv    a0, s3
        beqz  a2, r_ans
        mv    a0, s5
        j     r_ans
r_fill: mv    t6, a1                   # t6: R_FILL or R_DROP
        beqz  a2, 3f                   # t1, t2: held call w2 and its slot,
        mv    t1, s4                   # which it holds no more
        mv    t2, s5
        li    s5, E_BADF
        j     4f
3:      mv    t1, s2
        mv    t2, s3
        li    s3, E_BADF
4:      li    t3, 77
        li    t0, {R_DROP}
        beq   t6, t0, 5f
        li    a0, SYS_FILL
        mv    a1, t1
        mv    a2, t2
        sys                            # a3: the handle
        mv    t3, a0
5:      li    a0, SYS_REPLY
        mv    a1, t1
        mv    a2, t3
        sys
        mv    a0, t3
        li    t0, {R_DROP}
        bne   t6, t0, r_ans
        li    a0, 0
        j     r_ans
r_cross: mv   t2, s3                   # held call w2's slot
        beqz  a2, 6f
        mv    t2, s5
6:      mv    t1, s2                   # held call w3's thread
        beqz  a3, 7f
        mv    t1, s4
7:      li    a0, SYS_FILL
        mv    a1, t1
        mv    a2, t2
        mv    a3, a4
        sys
        j     r_ans
r_closed: mv  a2, s6
        mv    a3, s7
        li    a0, SYS_REPLY
        mv    a1, s0
        sys
        j     r_loop
r_sleep: mv   t3, a2                   # the handle
        mv    t4, a3                   # the ticks
        li    a0, SYS_RESERVE
        mv    a1, s0
        sys
        bltz  a0, r_ans
        mv    t5, a0
        csrr  a1, time
        add   a1, a1, t4
        li    a2, 0                    # the time's high word
        li    a0, SYS_SLEEP
        sys
        li    a0, SYS_FILL
        mv    a1, s0
        mv    a2, t5
        mv    a3, t3
        sys
        mv    a2, a0
        mv    a3, t5
        li    a0, SYS_REPLY
        mv    a1, s0
        sys
        j     r_loop
r_for:  li    a0, SYS_FILL
        mv    a1, a2
        mv    a2, a3
        mv    a3, a4
        sys
        j     r_ans
r_res2: li    a0, SYS_RESERVE
        mv    a1, s0
        sys
        mv    t3, a0
        li    a0, SYS_RESERVE
        mv    a1, s0
        sys
        mv    t4, a0
        li    a0, SYS_GIVE
        mv    a1, s0
        li    a2, 7
        sys
        mv    a4, a0
        mv    a2, t3
        mv    a3, t4
        li    a0, SYS_REPLY
        mv    a1, s0
        sys
        j     r_loop
"""


def rcall(op: int, *words: int | str, to: int | str = 1) -> str:
    """A call to the reserving server, process `to` (a number, or a
    label holding one), with op and up to three words."""
    load = f"li    a1, {to}" if isinstance(to, int) else f"lw    a1, {to}"
    regs = "".join(f"\n        li    a{i}, {w}" for i, w in enumerate(words, 3))
    return f"""
        li    a0, SYS_CALL
        {load}
        li    a2, {op}{regs}
        sys"""


def keep(*regs: str) -> str:
    """Save the reply's next words, a1 on, in regs: putn clobbers them."""
    return "".join(f"\n        mv    {r}, a{i}" for i, r in enumerate(regs, 1))


def until_held(k: int, to: int | str = 1) -> str:
    """Ask the server for held call k's slot until it holds one: a0."""
    return f"""
1:      {rcall(R_PEEK, k, to=to)}
        bgez  a0, 2f
        li    a0, SYS_YIELD
        sys
        j     1b
2:"""


def thread(entry: str, stack: str) -> str:
    """Start a thread of this process at entry: s8 its number, a0 0."""
    return f"""
        li    a0, SYS_THREAD
        la    a1, {entry}
        la    a2, {stack}
        li    a3, 0
        li    a4, 0
        sys
        mv    s8, a0
        li    a0, 0"""


JOIN = """
        li    a0, SYS_JOIN
        mv    a1, s8
        li    a2, JOIN_WAIT
        sys"""

TEXIT = """
        li    a0, SYS_TEXIT
        li    a1, 0
        sys"""


def stack(label: str) -> str:
    return f"        .align 1\n        .zero 60\n{label}:\n"


def iocall(fd: int | str) -> str:
    """A descriptor call the server answers with the handle fd names."""
    return sys("SYS_IOCALL", fd, "IO_LSEEK", 0, 0)


def test_reserve_takes_the_lowest_free_and_fill_names_the_handle():
    init = report(
        sys("SYS_SPAWN", 1),
        rcall(R_GIVE, 5),
        rcall(R_SLEEPFILL, 7, 0) + keep("s1"),  # fills what it reserved
        "mv a0, s1",
        iocall(1),
        iocall(0),
        rcall(R_RES2) + keep("s1", "s2"),  # two reserved, then a give
        "mv a0, s1",
        "mv a0, s2",  # give passes over both
        rcall(R_RES2) + keep("s1", "s2"),  # the reply freed them
        "mv a0, s1",
        "mv a0, s2",
        sys("SYS_DUP2", 0, 2),
        iocall(4),
    )
    assert said(kernel.run(init, RESERVER)) == [
        1,
        0,
        1,
        1,
        7,
        5,
        2,
        3,
        4,
        2,
        3,
        5,
        2,
        7,
    ]


def test_a_reserved_descriptor_is_nobodys_until_it_is_filled():
    # While the server holds init's call with descriptor 1 reserved for
    # it, a thread of init finds it names nothing, cannot be overwritten,
    # and is not a child's; then has the server fill it.
    side = f"""
t_side: {until_held(0)}
        sw    a0, t_res
        li    a0, SYS_CLOSE
        lw    a1, t_res
        sys
        sw    a0, t_res + 3
        li    a0, SYS_WRITE
        lw    a1, t_res
        la    a2, buf
        li    a3, 1
        sys
        sw    a0, t_res + 6
        li    a0, SYS_IOCALL
        lw    a1, t_res
        li    a2, IO_LSEEK
        sys
        sw    a0, t_res + 9
        li    a0, SYS_FDFLAGS
        lw    a1, t_res
        li    a2, 0
        sys
        sw    a0, t_res + 12
        li    a0, SYS_DUP2
        lw    a1, t_res
        li    a2, 5
        sys
        sw    a0, t_res + 15
        li    a0, SYS_DUP2
        li    a1, 0
        lw    a2, t_res
        sys
        sw    a0, t_res + 18
        li    a0, SYS_SPAWN
        li    a1, 2
        sys
        mv    a1, a0
        li    a0, SYS_WAIT
        sys
        sw    a1, t_res + 21
        {rcall(R_FILL, 0, 7)}
        sw    a0, t_res + 24
        {TEXIT}
        .align 1
t_res:  .words 9
{stack("t_stack")}"""
    child = f"""
        li    a0, SYS_DUP2
        li    a1, 0
        li    a2, 1
        sys
        mv    a1, a0
        {EXIT}
"""
    init = report(
        sys("SYS_SPAWN", 1),
        rcall(R_GIVE, 5),
        thread("t_side", "t_stack"),
        rcall(R_HOLD),  # answered by the fill
        JOIN,
        *(f"lw a0, t_res + {3 * k}" for k in range(9)),
        iocall(1),
        data=side,
    )
    assert said(kernel.run(init, RESERVER, child)) == [
        1,
        0,
        0,
        1,
        0,
        1,  # the slot reserved
        L["E_BADF"],  # close
        L["E_BADF"],  # write
        L["E_BADF"],  # iocall
        L["E_BADF"],  # fdflags
        L["E_BADF"],  # dup2 from it
        L["E_BUSY"],  # dup2 onto it
        1,  # the child's dup2 onto 1: free there
        1,  # the fill
        7,
    ]


def test_a_server_that_ends_frees_what_it_reserved():
    # A thread of init kills the server while it holds init's call with
    # descriptor 0 reserved: the call fails, and a new server finds 0
    # free.
    side = f"""
t_side: {until_held(0, to="srv")}
        sw    a0, t_res
        li    a0, SYS_KILL
        lw    a1, srv
        li    a2, KILL_ANY
        li    a3, SIGKILL
        sys
        {TEXIT}
        .align 1
srv:    .word 0
t_res:  .word 0
{stack("t_stack")}"""
    init = report(
        sys("SYS_SPAWN", 1) + "\n        sw    a0, srv",
        thread("t_side", "t_stack"),
        rcall(R_HOLD, to="srv"),
        JOIN,
        "lw a0, t_res",
        "lw a1, srv\n        li a0, SYS_WAIT\n        sys",
        sys("SYS_SPAWN", 1) + "\n        sw    a0, srv\n        li    a0, 0",
        rcall(R_RES2, to="srv") + keep("s1"),
        "mv a0, s1",
        data=side,
    )
    assert said(kernel.run(init, RESERVER)) == [
        1,
        0,
        L["E_NOPROC"],
        0,
        0,
        L["WAIT_KILLED"],
        0,
        0,
        1,
    ]


def test_a_caller_killed_while_held_leaves_nothing_behind():
    # Program 2's call is held with descriptor 0 reserved when init kills
    # it: the fill fails, no descriptor of it is left to close, and the
    # handle's count is as it was, so init's own copy closing tells the
    # server once.
    caller = f"""
        {rcall(R_HOLD)}
        {EXIT}
"""
    init = report(
        sys("SYS_SPAWN", 1),
        sys("SYS_SPAWN", 2),
        until_held(0),
        sys("SYS_KILL", 2, "FOR_SELF", "SIGKILL"),
        "li s1, 2\n        " + wait_for("s1"),
        rcall(R_FILL, 0, 7),
        rcall(R_SLEEPFILL, 7, 0),
        sys("SYS_CLOSE", 0),
        rcall(R_CLOSED) + keep("s1"),
        "mv a0, s1",
    )
    assert said(kernel.run(init, RESERVER, caller)) == [
        1,
        2,
        0,
        0,
        L["WAIT_KILLED"],
        L["E_NOPROC"],
        0,
        0,
        1,
        7,
    ]


def test_fill_takes_only_what_the_server_reserved_for_that_thread():
    # Both threads of program 2 call the server, which holds both with a
    # descriptor reserved for each. Neither's can be filled for the
    # other, and answering one frees its own alone.
    callers = f"""
        .gp   USER_GP
        {thread("c_side", "c_stack")}
        {rcall(R_HOLD)}
        {JOIN}
        li    a1, 0
        {EXIT}
c_side: {rcall(R_HOLD)}
        {TEXIT}
{stack("c_stack")}"""
    init = report(
        sys("SYS_SPAWN", 1),
        sys("SYS_SPAWN", 2),
        until_held(1),
        rcall(R_PEEK, 0),
        rcall(R_CROSS, 0, 1, 7),
        rcall(R_CROSS, 1, 0, 7),
        rcall(R_DROP, 1),
        rcall(R_FILL, 0, 7),
        "li s1, 2\n        " + wait_for("s1"),
    )
    out = said(kernel.run(init, RESERVER, callers))
    assert out[:2] == [1, 2]
    assert sorted(out[2:4]) == [0, 1]
    assert out[4:7] == [L["E_BADF"], L["E_BADF"], 0]
    assert out[7] == out[3]  # held call 0's own
    assert out[8] == L["WAIT_EXITED"]


def test_what_reserve_and_fill_refuse():
    init = report(
        sys("SYS_SPAWN", 1),
        rcall(R_FILLFOR, 0, 0, -1),
        rcall(R_FILLFOR, 0, 0, "NHANDLE"),
        rcall(R_FILLFOR, 2, 0, 5),  # no process 2
        rcall(R_FILLFOR, 0, -1, 5),
        rcall(R_FILLFOR, 0, "NDESC", 5),
        rcall(R_FILLFOR, 0, 0, 5),  # free, reserved for nobody
        rcall(R_GIVE, 2),
        # Open, and its handle and flags read as a reservation of process
        # 1's for init would: its number plus 1, and 0.
        rcall(R_FILLFOR, 0, 0, 5),
        iocall(0),  # still that handle
        sys("SYS_IOCALL", 0, "IO_FIRST", 0, 0),  # the lowest operation
        sys("SYS_RESERVE", 1),  # init holds no call of process 1's
        sys("SYS_FILL", 1, 1, 0),
        sys("SYS_RESERVE", 0),
    )
    assert said(kernel.run(init, RESERVER)) == [
        1,
        L["E_INVAL"],
        L["E_INVAL"],
        L["E_NOPROC"],
        L["E_BADF"],
        L["E_BADF"],
        L["E_BADF"],
        0,
        L["E_BADF"],
        2,
        2,
        L["E_NOPROC"],
        L["E_NOPROC"],
        L["E_NOPROC"],
    ]


@pytest.mark.parametrize("harts", [1, 3])
def test_a_reserved_descriptor_stays_reserved_while_a_thread_copies_over_all(
    harts,
):
    # A thread of init copies descriptor 0 onto every other, closing each
    # copy, round and round, while the server reserves one for init's
    # call, sleeps, and fills it. The copies never take the reserved one
    # (E_BUSY), so the fill lands on what reserve gave. The thread yields
    # after each lap, so that on one hart the others have their turns
    # sooner than at its slice's end.
    side = """
t_side: li    s1, 0                    # s1: E_BUSY answers
1:      li    s2, 1                    # s2: the descriptor
2:      li    a0, SYS_DUP2
        li    a1, 0
        mv    a2, s2
        sys
        li    t0, E_BUSY
        bne   a0, t0, 3f
        addi  s1, s1, 1
3:      bne   a0, s2, 4f
        li    a0, SYS_CLOSE
        mv    a1, s2
        sys
4:      addi  s2, s2, 1
        li    t0, NDESC
        blt   s2, t0, 2b
        li    a0, SYS_YIELD            # a lap: the others' turn
        sys
        lw    t0, t_stop
        beqz  t0, 1b
        li    a0, SYS_TEXIT
        mv    a1, s1
        sys
        .align 1
t_stop: .word 0
""" + stack("t_stack")
    init = report(
        sys("SYS_SPAWN", 1),
        rcall(R_GIVE, 5),
        thread("t_side", "t_stack"),
        rcall(R_SLEEPFILL, 7, 300_000) + keep("s1"),
        "mv a0, s1",
        "li t0, 1\n        sw t0, t_stop\n        li a0, 0",
        JOIN + keep("s2"),
        "mv a0, s2",
        data=side,
    )
    out = said(kernel.run(init, RESERVER, harts=harts))
    assert out[:3] == [1, 0, 0]
    assert out[3] >= 1 and out[3] == out[4]  # the fill took what reserve gave
    assert out[5:7] == [0, 0]
    assert out[7] > 0  # the copies did come to it


# Wait for the child whose number is in a0; leave its exit code in a0.
WAIT_A0 = """
        mv    a1, a0
        li    a0, SYS_WAIT
        sys
        mv    a0, a1"""


def test_a_descriptor_handed_to_a_thread_is_a_childs_too():
    # give and fill run through the reserve path, which writes the client
    # thread into the flags word; the handed descriptor must still carry
    # no flags, so a child gets it. Init's own thread is 0, so the call
    # comes from a second thread of init, whose number is not.
    side = f"""
t_side: {rcall(R_GIVE, 5)}
        {rcall(R_SLEEPFILL, 6, 0)}
        {TEXIT}
{stack("t_stack")}"""
    child = f"""
        {iocall(0)}
        mv    s1, a0
        {iocall(1)}
        li    t0, 100
        mul   s1, s1, t0
        add   a1, s1, a0
        {EXIT}
"""
    init = report(
        sys("SYS_SPAWN", 1),
        thread("t_side", "t_stack"),
        JOIN,
        sys("SYS_SPAWN", 2) + WAIT_A0,
        data=side,
    )
    assert said(kernel.run(init, RESERVER, child)) == [1, 0, 0, 506]


def count_open(label: str) -> str:
    """A function: a0 is how many of the caller's descriptors name something."""
    return f"""
{label}:
        li    t5, 0
        li    t6, 0
1:      li    a0, SYS_IOCALL
        mv    a1, t6
        li    a2, IO_LSEEK
        li    a3, 0
        li    a4, 0
        sys
        li    t0, E_BADF
        beq   a0, t0, 2f
        addi  t5, t5, 1
2:      addi  t6, t6, 1
        li    t0, NDESC
        blt   t6, t0, 1b
        mv    a0, t5
        ret
"""


def test_a_server_that_ends_leaves_no_descriptor_naming_it_anywhere():
    # Init and program 2 hold copies made every way there is, and an
    # earlier run of program 2 ended with some. The kernel stops looking
    # at the count it kept of them, so one missed on the way would leave
    # the last, here in program 2: E_NOPROC to use, and in time a call to
    # another process with the server's number.
    holder = f"""
        {sys("SYS_DUP2", 40, 79)}
        bltz  a0, h_end                # the earlier run: init has no 40 yet
        {sys("SYS_DUP2", 1, 80)}
        {sys("SYS_CLOSE", 0)}
        {rcall(R_GIVE, 8)}
        call  h_open
        mv    a2, a0
        li    a0, SYS_CALL             # tell init, which answers once
        li    a1, 0                    # the server has ended
        sys
        call  h_open
h_end:  mv    a1, a0
        {EXIT}
{count_open("h_open")}
"""
    init = report(
        sys("SYS_SPAWN", 1),
        rcall(R_GIVE, 5),
        rcall(R_GIVE, 6),
        sys("SYS_SPAWN", 2) + WAIT_A0,
        sys("SYS_DUP2", 0, 40),
        sys("SYS_DUP2", 1, 40),  # over one naming the same server
        sys("SYS_DUP2", 0, 80),
        sys("SYS_FDFLAGS", 80, "FD_NOINHERIT"),  # so not a child's
        sys("SYS_CLOSE", 1),
        rcall(R_SLEEPFILL, 7, 0),  # 1 again, by reserve and fill
        sys("SYS_SPAWN", 2) + "\n        mv s2, a0",
        "1: li a0, SYS_RECEIVE\n        sys\n        mv s3, a0\n"
        "        bltz a0, 1b\n        mv a0, a1",  # past a child's end
        "call i_open",
        sys("SYS_KILL", 1, "FOR_SELF", "SIGKILL"),
        "li s1, 1\n" + wait_for("s1"),
        "call i_open",
        "li a0, SYS_REPLY\n        mv a1, s3\n        sys",
        wait_for("s2") + "\n        mv a0, a1",
        data=count_open("i_open"),
    )
    out = said(kernel.run(init, RESERVER, holder))
    assert out[:10] == [1, 0, 1, L["E_BADF"], 40, 40, 80, 0, 0, 1]
    # Held as the server ends: 0, 1, 40, 80, and in program 2 also 79.
    # None after.
    assert out[11:] == [5, 4, 0, L["WAIT_KILLED"], 0, 0, 0]


def test_a_server_that_ends_leaves_another_servers_descriptors():
    init = report(
        sys("SYS_SPAWN", 1),
        sys("SYS_SPAWN", 1),
        rcall(R_GIVE, 5, to=2),
        rcall(R_GIVE, 6),
        rcall(R_GIVE, 7, to=2),
        sys("SYS_KILL", 1, "FOR_SELF", "SIGKILL"),
        "li s1, 1\n" + wait_for("s1"),
        iocall(0),
        iocall(1),
        iocall(2),
    )
    out = said(kernel.run(init, RESERVER))
    assert out == [1, 2, 0, 1, 2, 0, L["WAIT_KILLED"], 5, L["E_BADF"], 7]


def test_a_server_ending_costs_no_walk_of_every_descriptor():
    # One descriptor names the server, in init, the first process, and
    # one that did is closed: counted still, it would be looked for to the
    # end. The whole run takes far fewer steps than looking at every
    # descriptor of every slot (19,683, at 12 steps or more), which once
    # took 1.4 million with the kernel's lock held.
    init = f"""
        {sys("SYS_SPAWN", 1)}
        {rcall(R_GIVE, 5)}
        {sys("SYS_DUP2", 0, 1)}
        {sys("SYS_CLOSE", 1)}
        {sys("SYS_KILL", 1, "FOR_SELF", "SIGKILL")}
        li    s1, 1
        {wait_for("s1")}
        {exit_with("a0")}
"""
    result = kernel.run(init, RESERVER)
    assert result.code_of(0) == L["WAIT_KILLED"]
    assert result.steps < 200_000


def test_dup2_over_the_last_descriptor_of_a_handle_closes_it():
    # 1 names handle 6 alone until dup2 makes it another of handle 5's.
    # Onto itself dup2 changes nothing.
    init = report(
        sys("SYS_SPAWN", 1),
        rcall(R_GIVE, 5),
        rcall(R_GIVE, 6),
        sys("SYS_DUP2", 1, 1),
        iocall(1),
        rcall(R_CLOSED) + keep("s1"),
        "mv a0, s1",
        sys("SYS_DUP2", 0, 1),
        iocall(1),
        rcall(R_CLOSED) + keep("s1"),
        "mv a0, s1",
    )
    out = said(kernel.run(init, RESERVER))
    assert out == [1, 0, 1, 1, 6, 0, 0, 1, 5, 1, 6], out


def test_dup2_makes_a_copy_a_child_inherits_whatever_the_flags():
    # 0 is not to be inherited, nor was 1 until dup2 made it a copy of 0.
    child = f"""
        {iocall(0)}
        li    t0, 100
        mul   s1, a0, t0
        {iocall(1)}
        add   a1, s1, a0
        {EXIT}
"""
    init = report(
        sys("SYS_SPAWN", 1),
        rcall(R_GIVE, 5),
        rcall(R_GIVE, 6),
        sys("SYS_FDFLAGS", 0, "FD_NOINHERIT"),
        sys("SYS_FDFLAGS", 1, "FD_NOINHERIT"),
        sys("SYS_FDFLAGS", 0, "FD_NOINHERIT + 1"),  # no such flags: as it was
        sys("SYS_DUP2", 0, 1),
        sys("SYS_DUP2", 0, 0),  # onto itself: as it was
        sys("SYS_SPAWN", 2) + "\n        mv    s1, a0",
        wait_for("s1") + "\n        mv a0, a1",
    )
    out = said(kernel.run(init, RESERVER, child))
    assert out == [1, 0, 1, 0, 0, L["E_INVAL"], 1, 0, 2, 100 * L["E_BADF"] + 5], out
