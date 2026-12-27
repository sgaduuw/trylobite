"""A process's page tables under PAGES (tryst/kernel/space.tst): an entry
another of its threads mapped first stays, the page cleared for it goes
back, and no reserved page is lost. With the kernel lock held no two threads
can race, so each race is made by patching the compiled kernel."""

from pathlib import Path

import pytest

from tests.kernel import build, exit_with, kernel_with, run_image
from tests.test_ipc import window

# window() asks whether the window has a page before it takes one; without
# the look it maps a window that is there already.
LOOKS = "        beqz  a0, k$space.window$5\n"
LOOKS_NOT = "        j     k$space.window$5\n"

# grow_stack, between its reserve and its stack_to: another thread's whole
# grow (its own reserve and stack_to) comes first, then this one's, with the
# `have` it reserved from.
GROWS = """k$space.grow_stack$4:
        mv    a2, s2
        mv    a1, s3
        mv    a0, s1
        call  k$space.stack_to
"""
GROWS_AFTER_ANOTHER = """k$space.grow_stack$4:
        lw    a1, PCB_STACK(s1)
        sub   a0, s2, a1
        call  k$pages.reserve
        mv    a2, s2
        lw    a1, PCB_STACK(s1)
        mv    a0, s1
        call  k$space.stack_to
        mv    a2, s2
        mv    a1, s3
        mv    a0, s1
        call  k$space.stack_to
"""

# brk, after its own pages are mapped and before its raise: another
# thread's brk maps the next page and raises the heap past this one's need.
# s1 is the process, s2 the heap's first leaf entry, s6 the pages it needs.
RAISES = """k$space.brk$10:
        li    a1, 132
"""
RAISES_AFTER_ANOTHER = """k$space.brk$10:
        li    a0, 1
        call  k$pages.reserve
        call  k$pages.alloc
        mv    a2, a0
        add   a1, s2, s6
        mv    a0, s1
        call  k$space.map
        addi  a2, s6, 1
        li    a1, PCB_HEAP
        mv    a0, s1
        call  k$space.raise
        li    a1, 132
"""

FREE = """
        li    a0, SYS_INFO
        la    a1, info
        sys
        la    t0, info
        lw    {reg}, SI_FREE(t0)"""

# The window twice with a word stored between, the word read back: exits
# (pages gone) x 100 + the word.
WINDOW_TWICE = f"""
        {FREE.format(reg="s2")}
        {window(2)}
        li    t0, V_BLOCK + PAGE * 2
        li    t1, 7
        sw    t1, 0(t0)
        {window(2)}
        li    t0, V_BLOCK + PAGE * 2
        lw    s4, 0(t0)
        {FREE.format(reg="s3")}
        sub   a1, s2, s3
        li    t0, 100
        mul   a1, a1, t0
        add   a1, a1, s4
        {exit_with("a1")}
info:   .words SYSINFO / 3
"""

# A store three pages below its own page, a fault that grows the stack:
# exits with how many pages went.
STACK_DOWN = f"""
        {FREE.format(reg="s2")}
        li    t0, V_USER - PAGE / 2 - 3 * PAGE + 1
        li    t1, 7
        sw    t1, 0(t0)
        {FREE.format(reg="s3")}
        sub   a1, s2, s3
        {exit_with("a1")}
info:   .words SYSINFO / 3
"""


def code(program: str, patch: tuple[str, str] | None) -> int:
    kernel = str(kernel_with("kernel-tryst.s", *patch)) if patch else "include/kernel.s"
    return run_image(build(program, kernel=kernel)).code_of(0)


@pytest.mark.parametrize("raced", [False, True], ids=["as-built", "raced"])
def test_a_second_map_of_an_entry_keeps_the_first_and_gives_its_page_back(raced):
    # One page gone, for the window, and the word in it still there (which
    # only shows so much: the hart may hold the first translation either way).
    assert code(WINDOW_TWICE, (LOOKS, LOOKS_NOT) if raced else None) == 1 * 100 + 7


def test_a_stack_another_thread_grew_meanwhile_loses_no_reserved_page():
    as_built = code(STACK_DOWN, None)
    assert as_built > 0  # the store grew the stack
    assert code(STACK_DOWN, (GROWS, GROWS_AFTER_ANOTHER)) == as_built


# One page asked for: exits with the pages the answered break says.
ONE_PAGE = f"""
        li    a0, SYS_BRK
        li    a1, V_USER + 9842 + 1
        sys
        li    t0, V_USER + 9842
        sub   a0, a0, t0
        li    t0, PAGE
        div   a1, a0, t0
        {exit_with("a1")}
"""


def test_brk_answers_the_break_another_thread_raised():
    assert code(ONE_PAGE, None) == 1
    assert code(ONE_PAGE, (RAISES, RAISES_AFTER_ANOTHER)) == 2


# fault, as it starts on a load or store page fault (a0 the thread): another
# thread maps the faulting page first, as after a walk that missed its entry
# (detrytus isa.md 9.7). The page, its leaf entry 1, and a2, the address, are
# LOADS_UNMAPPED's, set as constants; a1, the cause, is not read again.
FAULTS = """k$space.fault$4:
        lw    a0, 141(a0)
"""
FAULTS_AFTER_A_MAP = """k$space.fault$4:
        addi  sp, sp, -3
        sw    a0, 0(sp)
        li    a0, 1
        call  k$pages.reserve
        call  k$pages.alloc
        mv    a2, a0
        lw    a0, 0(sp)
        lw    t0, PCB_SPACE(a0)
        li    t1, PCB_SIZE
        mul   t0, t0, t1
        la    t1, procs_at
        lw    a0, 0(t1)
        add   a0, a0, t0
        li    a1, 1
        call  k$space.map
        lw    a0, 0(sp)
        addi  sp, sp, 3
        li    a2, V_USER + 9843
        lw    a0, PCB_SPACE(a0)
"""

# A load from the heap's first page, which brk never gave (its first word):
# exits 5 if the load ran, the page zeroed.
LOADS_UNMAPPED = f"""
        li    t0, V_USER + 9843
        lw    a1, 0(t0)
        addi  a1, a1, 5
        {exit_with("a1")}
"""


def test_a_fault_on_an_entry_mapped_since_resumes_the_access():
    real = run_image(build(LOADS_UNMAPPED, kernel="include/kernel.s"))
    assert real.exits() == [] and "process 0 faulted, cause 7" in real.console
    assert code(LOADS_UNMAPPED, (FAULTS, FAULTS_AFTER_A_MAP)) == 5


def test_a_fault_past_user_top_ends_the_process():
    # No leaf entry decodes there (space::leaf_of). In a checked build an
    # index past the leaf table trips leaf's debug_assert; unchecked, the
    # word past the table is read instead, which this cannot see. A page
    # past USER_TOP, since USER_TOP + 1 would decode to NO_LEAF itself.
    run = run_image(build("        li t0, USER_TOP + PAGE + 1\n        lw a1, 0(t0)\n"))
    assert run.exits() == [] and "process 0 faulted, cause 7" in run.console


def test_the_checked_ci_runs_the_page_table_tests():
    # The past-USER_TOP guard and put's PAGES assert act only in a checked
    # build, which CI runs for the files its checked step lists.
    ci = Path(".github/workflows/ci.yml").read_text()
    step = ci.split("- name: Test the kernel with its checks", 1)[1].split(
        "- name:", 1
    )[0]
    run = next(line for line in step.splitlines() if line.strip().startswith("run:"))
    assert "tests/test_page_tables.py" in run.split()
