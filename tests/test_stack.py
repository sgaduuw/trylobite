"""The stack: a process starts with sp just below its environment and
arguments, under USER_SP, and its stack grows down from there through
the lower half of its own page and on into the pages below, which the
kernel maps as the stack reaches them: at a page fault, or when a
kernel copy reaches one (include/layout.s, STACK_LEAF, PCB_STACK)."""

import pytest

from tests.kernel import exit_with, join, run, thread, wait_for
from tools import fs

L = fs.L
PAGE = L["PAGE"]

COUNT_FREE = """
        li    a0, SYS_INFO
        la    a1, info
        sys
        la    t0, info
        lw    {reg}, SI_FREE(t0)
"""


def test_a_process_starts_with_sp_below_user_sp():
    program = f"""
        li    t0, USER_SP
        sub   a1, t0, sp               # how far below, a multiple of SP_ALIGN
        {exit_with("a1")}
"""
    gap = run(program).code_of(0)
    assert gap > 0
    assert gap % L["SP_ALIGN"] == 0


def test_the_stack_grows_into_the_pages_below():
    # Five pages down, a word written and read back; on the way the
    # pages between come too, and stay its own.
    program = f"""
        li    t0, 5 * PAGE
        sub   sp, sp, t0
        li    t1, 7
        sw    t1, 0(sp)
        li    t0, 2 * PAGE
        add   t2, sp, t0
        sw    t1, 0(t2)                # a page in between: there already
        lw    a1, 0(sp)
        lw    t1, 0(t2)
        add   a1, a1, t1
        {exit_with("a1")}
"""
    assert run(program).code_of(0) == 14


def test_a_kernel_copy_reaches_stack_pages_too():
    # sysinfo fills a buffer three pages down, which nothing has touched:
    # the kernel maps it as it copies, as a fault would.
    program = f"""
        li    t0, 3 * PAGE
        sub   s1, sp, t0
        li    a0, SYS_INFO
        mv    a1, s1
        sys
        mv    a1, a0                   # 0: it was there to fill
        lw    t0, SI_FREE(s1)
        bgtz  t0, 1f                   # some pages free, as it says
        li    a1, 1
1:
        {exit_with("a1")}
info:   .words SYSINFO / 3
"""
    assert run(program).code_of(0) == 0


@pytest.mark.parametrize(
    "low, ends", [("V_STACK_LOW", False), ("V_STACK_LOW - 1", True)]
)
def test_the_stack_stops_above_the_device_pages(low, ends):
    # A store into its lowest page goes on, with RAM for all of it; one into
    # the guard page under STACK_LEAF faults, as before; init hears how its
    # child ended.
    init = f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        {wait_for("s1")}
        li    t0, 100
        mul   a0, a0, t0
        add   a1, a1, a0
        {exit_with("a1")}
"""
    child = f"""
        li    t0, {low}
        st    zero, 0(t0)
        {exit_with("zero")}
"""
    result = run(init, child, ram_pages=L["LEAF_HALF"] + 200, max_steps=200_000_000)
    fault = 100 * L["WAIT_FAULTED"] + L["CAUSE_STORE_PAGE"]
    assert result.code_of(0) == (fault if ends else 100 * L["WAIT_EXITED"])


@pytest.mark.parametrize("at, pages", [(["0"], 1), (["-1"], 2), (["0", "-1"], 2)])
def test_the_stack_grows_to_the_page_touched_and_no_further(at, pages):
    # The first tryte of the page below the process's own, and the one under
    # it. Two pages at once or one after the other are two.
    touch = "".join(
        f"""
        li    t0, V_USER - 9841 - PAGE + {a}
        st    zero, 0(t0)"""
        for a in at
    )
    program = f"""
{COUNT_FREE.format(reg="s2")}
        {touch}
{COUNT_FREE.format(reg="s3")}
        sub   a1, s2, s3
        {exit_with("a1")}
info:   .words SYSINFO / 3
"""
    assert run(program).code_of(0) == pages


def test_puts_reads_a_string_on_a_stack_page_not_there_yet():
    # An empty one: the page comes, zeroed, as for any other call.
    program = f"""
        li    a0, SYS_PUTS
        li    a1, V_USER - 2 * PAGE
        sys
        {exit_with("a0")}
"""
    assert run(program).code_of(0) == 0


def test_a_jump_into_the_stacks_reach_is_a_fault():
    init = f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        {wait_for("s1")}
        li    t0, 100
        mul   a0, a0, t0
        add   a1, a1, a0
        {exit_with("a1")}
"""
    child = """
        li    t0, V_USER - 2 * PAGE
        jalr  zero, 0(t0)
"""
    fault = 100 * L["WAIT_FAULTED"] + 6  # a fetch page fault (detrytus isa.md 8.5)
    assert run(init, child).code_of(0) == fault


def test_a_thread_grows_its_processs_stack():
    # The thread stores two pages down, and its process finds it there: two
    # pages fewer are free.
    program = f"""
{COUNT_FREE.format(reg="s2")}
        {thread("worker")}
        mv    s1, a0
        {join("s1")}
{COUNT_FREE.format(reg="s3")}
        sub   a1, s2, s3
        li    t0, 100
        mul   a1, a1, t0
        li    t0, V_USER - 2 * PAGE
        lw    t1, 0(t0)
        add   a1, a1, t1
        {exit_with("a1")}
worker: li    t0, V_USER - 2 * PAGE
        li    t1, 7
        sw    t1, 0(t0)
        li    a0, SYS_TEXIT
        li    a1, 0
        sys
info:   .words SYSINFO / 3
"""
    assert run(program).code_of(0) == 207


def test_stack_pages_go_back_when_the_process_ends():
    init = f"""
{COUNT_FREE.format(reg="s2")}
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        {wait_for("s1")}
{COUNT_FREE.format(reg="s3")}
        sub   a1, s3, s2               # 0: all back
        {exit_with("a1")}
info:   .words SYSINFO / 3
"""
    child = """
        li    t0, 4 * PAGE
        sub   sp, sp, t0
        sw    t0, 0(sp)
        li    a0, SYS_EXIT
        li    a1, 0
        sys
"""
    assert run(init, prog1=child).code_of(0) == 0
