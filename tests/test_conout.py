"""SYS_CONOUT: the console's driver prints through the kernel, under its
lock, so that the kernel's lines and a program's do not land inside each
other (docs/kernel.md, The console)."""

import re

import pytest

from tests import kernel
from tests.test_files import L, report
from tests.test_wait import spin

WIDE = 240  # trytes of each line the race test writes, one write each
ROUNDS = 40


def conout(at: str, n: int | str) -> str:
    return f"""
        li    a0, SYS_CONOUT
        li    a1, {at}
        li    a2, {n}
        sys"""


def test_only_the_consoles_driver_may_and_a_bad_buffer_prints_nothing():
    # The last 3 trytes of init's own page are Qs, and the page past it is
    # not init's: a write of 6 from there is E_RANGE and prints no Q. Then
    # "hi\n" and what the kernel's log holds, which has no "hi" in it.
    end = "V_USER + 9842"
    fill = f"""
        li    t0, {end} - 3
        li    t1, {end}
        li    t2, 'Q'
1:      st    t2, 0(t0)
        addi  t0, t0, 1
        blt   t0, t1, 1b
        la    t0, buf
        li    t1, 'h'
        st    t1, 0(t0)
        li    t1, 'i'
        st    t1, 1(t0)
        li    t1, 10
        st    t1, 2(t0)
        li    a0, 0"""
    program = report(
        fill,
        conout("buf", 3),  # before it drives the console: E_PERM
        "li a0, SYS_DRIVE\n        li a1, SRC_CONSOLE\n        sys",
        conout("buf", -1),
        conout(f"{end} - 3", 6),
        conout(end, 1),
        conout("buf", 0),
        conout("buf", 3),
        # The log, from its start, read into the buffer and printed again.
        "li a0, SYS_LOG\n        la a1, buf\n        li a2, 300\n"
        "        li a3, 0\n        sys\n        mv s1, a0\n"
        "        li a0, SYS_CONOUT\n        la a1, buf\n        mv a2, s1\n"
        "        sys\n        mv a0, s1",
    )
    result = kernel.run(program)
    assert result.exit_code == 0, result.console
    said = result.console.split("trylobite: starting init\n", 1)[1]
    answers = [0, "E_PERM", 0, "E_INVAL", "E_RANGE", "E_RANGE", 0]
    want = " ".join(str(L.get(a, a)) for a in answers) + " hi\n0 "
    assert said.startswith(want), result.console
    read = re.search(r"(\d+) trylobite: process 0 exited", said)
    assert read and int(read[1]) > 0, result.console  # the log had lines
    assert "Q" not in result.console
    assert result.console.count("hi\n") == 1, result.console  # not in the log


# Init writes ROUNDS lines through the console server while a child it has
# just started ends on another hart, so that the kernel says so at the
# same time. Measured on main before SYS_CONOUT (consd storing each tryte
# to the register itself): a child that spins 400 to 850 steps first ends
# while consd prints, and every one of these delays split lines; one of
# 300 or less ended before, one of 1,000 after.
RACE = f"""
        la    t0, line
        li    t1, {WIDE}
        li    t2, 'x'
1:      st    t2, 0(t0)
        addi  t0, t0, 1
        addi  t1, t1, -1
        bnez  t1, 1b
        li    t2, 10
        st    t2, 0(t0)
        li    s2, {ROUNDS}
2:      li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        CALL_CONSOLE
        li    a2, CN_WRITE
        la    a3, line
        li    a4, {WIDE + 1}
        sys
        {kernel.wait_for("s1")}
        addi  s2, s2, -1
        bnez  s2, 2b
        li    a1, 0
        {kernel.EXIT}
        .align 1
line:   .zero {WIDE + 1}
"""


@pytest.mark.parametrize("delay", [400, 500, 600, 700, 800])
def test_a_kernel_line_never_lands_inside_a_programs(delay):
    child = f"{spin(delay)}\n        li a1, 0\n        {kernel.EXIT}"
    result = kernel.run(RACE, child, console=True, harts=3)
    assert result.exit_code == 0, result.console
    lines = result.console.split("trylobite: starting init\n", 1)[1].splitlines()
    ours = [s for s in lines if s == "x" * WIDE]
    whole = rf"x{{{WIDE}}}|trylobite: (process \d+|all processes) exited .*"
    assert len(ours) == ROUNDS, result.console
    assert all(re.fullmatch(whole, s) for s in lines), result.console


HEAP = "(V_USER + 9842)"  # a one-page program's heap (test_brk)
LONG = 3000


def test_a_buffer_across_two_pages_prints_whole_while_another_hart_prints():
    # conout prints a page's part at a time, each under C, so another
    # line can land between two only if its printer does not wait for K
    # (MEASURED 2026-12-31: putc's, when C4a first let it run without
    # K). LONG x's straddle the heap's two pages, half in each.
    at = f"{HEAP} + PAGE - {LONG // 2}"
    program = f"""
        li    a0, SYS_DRIVE
        li    a1, SRC_CONSOLE
        sys
        li    a0, SYS_BRK
        li    a1, {HEAP} + PAGE + 1
        sys
        li    t0, {at}
        li    t1, {LONG}
        li    t2, 'x'
1:      st    t2, 0(t0)
        addi  t0, t0, 1
        addi  t1, t1, -1
        bnez  t1, 1b
        li    t2, 10
        st    t2, 0(t0)
        {conout(at, LONG + 1)}
        {kernel.exit_with("a0")}
    """
    result = kernel.run(kernel.SPAWN_BOTH, program, kernel.PUTC_LOOP)
    assert result.code_of(1) == 0, result.console
    assert result.console.count("y\n") >= 1000, result.console  # it printed
    assert "x" * LONG + "\n" in result.console, result.console


H27 = (3**27 - 1) // 2  # the largest word


def test_a_length_past_the_callers_pages_is_e_range_even_when_a_plus_n_wraps():
    # buf is init's; buf + H27 wraps to a negative address, below buf, so
    # the loops in conout never run and it says 0 though no tryte of the
    # range past buf's pages is the caller's (layout.s: E_RANGE).
    program = report(
        "li a0, SYS_DRIVE\n        li a1, SRC_CONSOLE\n        sys",
        conout("buf", H27),
        conout("buf", H27 - 20000),
        conout("buf", 2 * 10**12),  # no wrap: E_RANGE, for comparison
    )
    result = kernel.run(program)
    assert result.exit_code == 0, result.console
    said = result.console.split("trylobite: starting init\n", 1)[1]
    want = " ".join(str(a) for a in [0, L["E_RANGE"], L["E_RANGE"], L["E_RANGE"]])
    assert said.startswith(want), said


def test_the_consoles_own_registers_are_not_a_buffer():
    # The driver's mapped register
    # page is not RAM of its own, so user_at refuses it and the kernel reads
    # no register (a read of the input register could consume a key).
    program = report(
        "li a0, SYS_DRIVE\n        li a1, SRC_CONSOLE\n        sys",
        conout("V_DEVICE", 1),
        conout("V_DEVICE + 6", 1),
    )
    result = kernel.run(program)
    said = result.console.split("trylobite: starting init\n", 1)[1]
    want = " ".join(str(a) for a in [0, L["E_RANGE"], L["E_RANGE"]])
    assert said.startswith(want), said


def test_a_buffer_across_two_pages_prints_whole():
    # Five trytes at the top of the stack page below init's
    # own page, then the own page's first: six from two pages.
    first = "V_USER - 9841"
    fill = f"""
        li    t0, {first} - 5
        li    t1, {first}
        li    t2, 'A'
1:      st    t2, 0(t0)
        addi  t2, t2, 1
        addi  t0, t0, 1
        blt   t0, t1, 1b
        st    t2, 0(t0)                # F, the own page's first
        li    a0, SYS_DRIVE
        li    a1, SRC_CONSOLE
        sys"""
    program = report(fill, conout(f"{first} - 5", 6), conout(f"{first} - 5", 5))
    result = kernel.run(program)
    said = result.console.split("trylobite: starting init\n", 1)[1]
    # The sixth tryte is the own page's: a print that ran on past the stack
    # page's end would read another page there.
    assert said.startswith("0 ABCDEF0 ABCDE0 "), repr(said)
