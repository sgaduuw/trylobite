"""getc waits for input while the console is open: console input wakes
the reader through the interrupt controller, and only a closed console
makes getc return GETC_NONE.

`run` closes the console behind its input, so these tests type into the
debugger, which keeps it open until eof. Each `step` is long enough for
the program to be waiting in getc before the next line is typed."""

import re

import pytest

from tests.kernel import (
    EXIT,
    GETC,
    GETPID_LOOP,
    ROOT,
    SPAWN_BOTH,
    after_boot,
    assemble_file,
    bin_disk,
    build,
    debug_session,
    run,
    wait_for,
)
from tests.test_ipc import QPINFO, spawn, until_state

WAIT = "step 300000\n"

# Print every character read until getc says there is none, then exit
# with what it said.
ECHO = f"""
1:      {GETC}
        bltz  a0, 2f
        mv    a1, a0
        li    a0, SYS_PUTC
        sys
        j     1b
2:      mv    a1, a0
        {EXIT}
"""

# Read one character and exit with it.
ONE = f"""
        {GETC}
        mv    a1, a0
        {EXIT}
"""


def program_output(session: str) -> str:
    """The program's output alone: the debugger's own lines dropped."""
    return re.sub(r"=> -?\d+ <[^\n]*\n|stopped: [^\n]*\n", "", session)


def test_getc_waits_for_input_and_only_eof_ends_it():
    image = build(ECHO, console=True)
    ticks = f"xp {image.labels['ticks'] + image.symbols['KOFF']} 1\n"
    # Each wait is read across: the timer interrupts so far, then 200,000
    # steps of nothing but waiting, then the count again. Before each
    # input's wait, 100,000 steps let the reader echo it and wait again.
    wait = f"{ticks}step 200000\n{ticks}"
    out = debug_session(
        image,
        f"step 300000\n{wait}input ab\\n\n"
        f"step 100000\n{wait}input c\n"
        f"step 100000\n{wait}eof\ncontinue\n",
    )
    # Each piece of input came after a wait, and the reader was still there
    # to echo it: it never saw GETC_NONE until eof.
    steps = [m.start() for m in re.finditer(r"=> -?\d+ <", out)]
    assert len(steps) == 6, out
    # The echoed c starts a line; the debugger's own lines may hold a c too.
    echo_c = out.index("\nc", steps[3])
    assert steps[1] < out.index("ab\n") < steps[2] < echo_c < steps[4]
    assert out.index("exited with code -1") > steps[5]
    # Waiting is sleeping, not polling: no timer interrupt came during
    # any of the waits.
    reads = [int(v) for v in re.findall(r"^ *-?\d+  +(-?\d+)  0t[-0+]{27}$", out, re.M)]
    assert len(reads) == 6, out
    assert reads[0::2] == reads[1::2], (reads, out)


def test_eof_wakes_a_waiting_reader_with_none():
    out = debug_session(build(ECHO, console=True), f"{WAIT}eof\ncontinue\n")
    waited = re.search(r"=> -?\d+ <", out).start()
    assert out.index("process 0 exited with code -1") > waited, out


def test_input_goes_to_every_waiting_reader_once():
    init = SPAWN_BOTH
    out = debug_session(
        build(init, ONE, ONE, console=True), f"{WAIT}input xy\ncontinue\n"
    )
    codes = sorted(
        int(c) for c in re.findall(r"process [23] exited with code (-?\d+)", out)
    )
    assert codes == [ord("x"), ord("y")], out


def test_waiting_readers_are_served_in_process_order():
    # Both wait before anything is typed, process 3 the first to, since 2
    # sleeps until 3 has its read held.
    late = f"""
        li    a0, SYS_RECV
        sys
{ONE}"""
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {spawn(2, "s2")}
        {until_state("s2", "ST_REPLY")}
        li    a0, SYS_SEND
        mv    a1, s1
        li    a2, 1
        sys
        {wait_for("s1")}
        {wait_for("s2")}
        li    a1, 0
        {EXIT}
{QPINFO}"""
    out = debug_session(
        build(init, late, ONE, console=True), f"{WAIT}input xy\ncontinue\n"
    )
    codes = re.findall(r"process ([23]) exited with code (-?\d+)", out)
    assert sorted(codes) == [("2", str(ord("x"))), ("3", str(ord("y")))], out


def test_a_reader_left_waiting_after_the_others_is_woken_by_eof():
    out = debug_session(
        build(SPAWN_BOTH, ONE, ONE, console=True),
        f"{WAIT}input z\n{WAIT}eof\ncontinue\n",
    )
    codes = sorted(
        int(c) for c in re.findall(r"process [23] exited with code (-?\d+)", out)
    )
    assert codes == [-1, ord("z")], out


# Give the console to program 1, which only sleeps, so that the server
# takes in all that is typed though nobody reads; then sleep, waiting for a word
# that nobody sends, or print what there is (ECHO).
FOREGROUND = """
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    a3, a0
        CALL_CONSOLE
        li    a2, CN_FOREGROUND
        sys"""
SLEEP = f"li a0, SYS_RECV\n        sys\n        {EXIT}"
MORE_THAN_FITS = "".join(chr(ord("a") + k % 26) for k in range(200))  # 81 fit


def test_more_than_the_server_holds_waits_in_the_console_in_order():
    program = FOREGROUND + ECHO
    result = run(program, SLEEP, input=MORE_THAN_FITS, console=True)
    assert MORE_THAN_FITS in result.console


def test_a_server_that_can_hold_no_more_sleeps():
    # The console still has input, but no interrupt is asked for: it would
    # come at once, and again, for ever.
    image = build(f"{FOREGROUND}\n        {SLEEP}", SLEEP, console=True)
    ticks = f"xp {image.labels['ticks'] + image.symbols['KOFF']} 1\n"
    out = debug_session(
        image,
        f"{WAIT}input {MORE_THAN_FITS}\nstep 100000\n{ticks}step 200000\n{ticks}",
    )
    before, after = re.findall(r"^ *-?\d+  +(-?\d+)  0t[-0+]{27}$", out, re.M)
    assert before == after, out


# Write 16 pages of its heap, which are zeros, in one call.
LONG_WRITE = f"""
        .gp   USER_GP
        li    a0, SYS_BRK
        li    a1, V_USER + 9842 + PAGE * 16
        sys
        CALL_CONSOLE
        li    a2, CN_WRITE
        li    a3, V_USER + 9842
        li    a4, PAGE * 16
        sys
        li    a1, 0
        {EXIT}"""


@pytest.mark.parametrize("harts", [1, 3])
def test_input_for_a_reader_that_has_gone_is_the_next_readers(harts):
    # The reader is killed, and the x typed, while the server is at work
    # on a long write. The kernel tells it of the x first and of the
    # reader's end after, so it tries the reader, which has gone, and
    # must keep the x for init. init prints a K when it has killed it.
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {until_state("s1", "ST_REPLY")}
        {spawn(2, "s2")}
        {until_state("s2", "ST_REPLY")}
        li    a0, SYS_KILL
        mv    a1, s1
        li    a2, FOR_SELF
        li    a3, SIGKILL
        sys
        li    a1, 'K'
        li    a0, SYS_PUTC
        sys
        {wait_for("s2")}
        {GETC}
        mv    a1, a0
        {EXIT}
{QPINFO}"""
    image = build(init, ONE, LONG_WRITE, console=True, ram_pages=120)
    out = debug_session(
        image, f"step 700000\ninput x\n{WAIT * 20}eof\ncontinue\n", harts=harts
    )
    typed = out.index("=> ")
    assert "K" in out[:typed].split("starting init")[1], out[-3000:]
    assert "\0" in out[:typed] and "\0" in out[typed:], "not while it writes"
    assert "process 0 exited with code 120" in out, out[-3000:]


def test_the_shell_waits_at_its_prompt_for_what_is_typed():
    shell = assemble_file(ROOT / "shell.s")
    out = program_output(
        debug_session(
            shell,
            f"{WAIT}input hello\\n\n{WAIT}input exit\\n\ncontinue\n",
            disk=bin_disk(),
        )
    )
    assert after_boot(out).startswith(
        "$ hello\n"
        "hello from a balanced-ternary machine\n"
        "trylobite: process 8 exited with code 0\n"
        "$ exit\n"
        "trylobite: process 7 exited with code 0\n"
        "trylobite: process 0 exited with code 0\n"
    ), out


# Spin for a long time, then exit with 7: keeps a hart busy in user mode.
SPIN = f"""
        li    t0, 400000
1:      addi  t0, t0, -1
        bnez  t0, 1b
        li    a1, 7
        {EXIT}
"""


def test_input_wakes_a_reader_while_another_process_keeps_the_hart_busy():
    # On one hart the spinner is running when the input comes, so the
    # interrupt lands in user mode and the kernel serves it from there.
    out = debug_session(
        build(SPAWN_BOTH, ONE, SPIN, console=True), f"{WAIT}input q\n{WAIT}", harts=1
    )
    assert f"process 2 exited with code {ord('q')}" in out, out
    assert "process 3 exited" not in out, out  # it was still spinning


def test_input_wakes_a_reader_while_another_process_keeps_making_system_calls():
    # On one hart the looper is running when the input comes. The
    # interrupt hands it back to the looper, which still makes the call
    # after call it was making; the console server and the reader it
    # wakes get the hart when the looper's slice ends.
    out = debug_session(
        build(SPAWN_BOTH, ONE, GETPID_LOOP, console=True),
        f"{WAIT}input q\n{WAIT}",
        harts=1,
    )
    assert f"process 2 exited with code {ord('q')}" in out, out
    assert "process 3 exited" not in out, out  # it was still asking
