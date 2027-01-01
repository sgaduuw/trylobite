"""A process's page tables under PAGES (tryst/kernel/space.tst): an entry
another of its threads mapped first stays, the page cleared for it goes
back, and no reserved page is lost. With the kernel lock held no two threads
could race, so each race is made by patching the compiled kernel; since C4b,
which runs these paths without it, they are run as well (at the end)."""

from pathlib import Path

import pytest

from tests.kernel import build, exit_with, faults, kernel_with, run_image, wait_for
from tests.test_ipc import window

# window() asks whether the window has a page before it takes one; without
# the look it maps a window that is there already.
LOOKS = "        beqz  a0, k$space.window$5\n"
LOOKS_NOT = "        j     k$space.window$5\n"

# grow_stack, between its reserve and its stack_to: another thread's whole
# grow (its own reserve and stack_to) comes first, then this one's, with the
# `have` it reserved from.
GROWS = """k$space.grow_stack$6:
        mv    a2, s2
        mv    a1, s3
        mv    a0, s1
        call  k$space.stack_to
"""
GROWS_AFTER_ANOTHER = """k$space.grow_stack$6:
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
RAISES = """k$space.brk$12:
        li    a1, 132
"""
RAISES_AFTER_ANOTHER = """k$space.brk$12:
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


# fault, as it starts on a load or store page fault (t0 the thread): another
# thread maps the faulting page first, as after a walk that missed its entry
# (detrytus isa.md 9.7). The page, its leaf entry 1, and a2, the address, are
# LOADS_UNMAPPED's, set as constants; a1, the cause, is not read again.
FAULTS = """k$space.fault$4:
        lw    a0, 141(t0)
"""
FAULTS_AFTER_A_MAP = """k$space.fault$4:
        addi  sp, sp, -3
        sw    t0, 0(sp)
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
        lw    t0, 0(sp)
        addi  sp, sp, 3
        li    a2, V_USER + 9843
        lw    a0, PCB_SPACE(t0)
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


# Without K (C4b) the races above are real: two threads of one process ask,
# on two harts, for the same window, the same heap or the same stack page,
# each held after its look (grow_hold) so that the other looks too and both
# map. map gives the second page back (pages_back counts it, the test's
# precondition), and init, which reads the free pages before it spawns the
# process and after it waits for it, exits with how many went: none, every
# page the process took came back.
RACES = {
    "window": "li    a0, SYS_WINDOW\n        li    a1, 2\n        sys",
    "brk": "li    a0, SYS_BRK\n        li    a1, V_USER + 9842 + 2 * PAGE\n        sys",
    "stack": "li    t0, V_USER - PAGE / 2 - 3 * PAGE + 1\n        sw    zero, 0(t0)",
}
TWO_THREADS = """
        .gp   USER_GP
        li    a0, SYS_THREAD
        la    a1, other
        li    a2, V_USER - 6000
        li    a3, 0
        li    a4, 0
        sys
        mv    s1, a0
        {op}
        li    a0, SYS_JOIN
        mv    a1, s1
        li    a2, JOIN_WAIT
        sys
        {exit}
other:  {op}
        li    a0, SYS_TEXIT
        li    a1, 0
        sys
"""
FREE_AROUND = f"""
        {FREE.format(reg="s2")}
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        {wait_for("s1")}
        {FREE.format(reg="s3")}
        sub   a1, s2, s3
        {exit_with("a1")}
        .align 1
info:   .words SYSINFO / 3
"""
GROW_HELD = 1_500_000  # ticks: the other thread looks long before


@pytest.mark.parametrize("harts", [2, 3])
@pytest.mark.parametrize("race", sorted(RACES))
def test_two_threads_that_grow_the_same_pages_lose_none(race, harts):
    child = TWO_THREADS.format(op=RACES[race], exit=exit_with("zero"))
    kernel = kernel_with(
        "data.s", "grow_hold: .word 0", f"grow_hold: .word {GROW_HELD}"
    )
    image = build(FREE_AROUND, child, kernel=str(kernel))
    result = run_image(image, harts=harts, max_steps=40_000_000)
    assert result.code_of(1) == 0, result.console[-300:]
    (back,) = result.words([image.labels["pages_back"] + image.symbols["KOFF"]])
    assert back >= 1, back  # precondition: both mapped, one gave its page back
    assert result.code_of(0) == 0, result.console[-300:]  # pages gone for good


# A fault that finds its stack page missing, and then, before it reads
# PCB_STACK, another thread's deeper fault maps that page and raises
# PCB_STACK past it: it walks again, and does not end a valid access (C4b's
# review). The patch holds the first fault's look open at the point between
# the two, for its address only, and counts in pages_back (borrowed: no map
# here gives a page back) that the other raised the stack within it.
SHALLOW = "V_USER - PAGE / 2 - 3 * PAGE + 1"  # need 3: looks first
DEEP = "V_USER - PAGE / 2 - 4 * PAGE + 1"  # need 4: grows past it
HOLD_SHALLOW = f"""k$space.fault$6:
        li    t1, {SHALLOW}
        bne   a2, t1, 9f
        csrr  t1, time
        li    t2, {GROW_HELD}
        add   t2, t1, t2
8:      csrr  t1, time
        blt   t1, t2, 8b
        lw    t1, PCB_STACK(t0)
        li    t2, 4
        bne   t1, t2, 9f
        la    t1, pages_back
        lw    t2, 0(t1)
        addi  t2, t2, 1
        sw    t2, 0(t1)
9:
"""
DEEPER_MEANWHILE = f"""
        .gp   USER_GP
        li    a0, SYS_THREAD
        la    a1, other
        li    a2, V_USER - 6000
        li    a3, 0
        li    a4, 0
        sys
        mv    s1, a0
        li    t0, {SHALLOW}
        sw    zero, 0(t0)
        li    a0, SYS_JOIN
        mv    a1, s1
        li    a2, JOIN_WAIT
        sys
        {exit_with("zero")}
other:  li    t0, 400000
1:      csrr  t1, time
        blt   t1, t0, 1b
        li    t0, {DEEP}
        sw    zero, 0(t0)
        li    a0, SYS_TEXIT
        li    a1, 0
        sys
"""


@pytest.mark.parametrize("harts", [2, 3])
def test_a_fault_whose_page_another_thread_mapped_meanwhile_goes_on(harts):
    kernel = kernel_with("kernel-tryst.s", "k$space.fault$6:\n", HOLD_SHALLOW)
    init = f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        {wait_for("s1")}
        {exit_with("zero")}
"""
    image = build(init, DEEPER_MEANWHILE, kernel=str(kernel))
    result = run_image(image, harts=harts, max_steps=60_000_000)
    (came,) = result.words([image.labels["pages_back"] + image.symbols["KOFF"]])
    assert came == 1, (came, result.console[-300:])  # precondition: it raised first
    assert result.code_of(1) == 0, result.console[-300:]


# The same two faults, but the first one's reserve fails, as it would with
# memory gone, held open while the deeper fault maps past its page and
# raises the stack past it: the re-read answers, so its access walks again
# rather than ending the process (C4b's fix review; the look at the page
# itself, before the other's raise, is the test further down). With no
# other thread to map it the refusal ends the process, as a fault out of
# memory does: the patch is a real
# refusal, not a pass, and so it does when only a page above the one it
# wants is mapped. The patch refuses only a reserve of 3 pages, the shallow
# fault's (the child has no stack pages before it, measured) or the deep
# one's after the first page, and counts in pages_back (borrowed) each
# refusal it made.
REFUSE_SHALLOW = f"""k$pages.reserve:
        li    t1, 3
        bne   a0, t1, 9f
        csrr  t1, time
        li    t2, {GROW_HELD}
        add   t2, t1, t2
8:      csrr  t1, time
        blt   t1, t2, 8b
        la    t1, pages_back
        lw    t2, 0(t1)
        addi  t2, t2, 1
        sw    t2, 0(t1)
        li    a0, -1
        ret
9:
"""
SHALLOW_ALONE = f"""
        .gp   USER_GP
        li    t0, {SHALLOW}
        sw    zero, 0(t0)
        {exit_with("zero")}
"""
# The stack's first page mapped, then the deep fault's 3 more refused: the
# page it wants is not there, though one above it is, so it ends.
TOP_THEN_DEEP = f"""
        .gp   USER_GP
        li    t0, V_USER - PAGE / 2 - PAGE + 1
        sw    zero, 0(t0)
        li    t0, {DEEP}
        sw    zero, 0(t0)
        {exit_with("zero")}
"""
CHILDREN = {"other": DEEPER_MEANWHILE, "alone": SHALLOW_ALONE, "above": TOP_THEN_DEEP}


@pytest.mark.parametrize("harts", [2, 3])
@pytest.mark.parametrize("child", sorted(CHILDREN))
def test_a_fault_out_of_memory_goes_on_if_another_thread_mapped_its_page(harts, child):
    kernel = kernel_with("kernel-tryst.s", "k$pages.reserve:\n", REFUSE_SHALLOW)
    init = f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        {wait_for("s1")}
        {exit_with("zero")}
"""
    image = build(init, CHILDREN[child], kernel=str(kernel))
    result = run_image(image, harts=harts, max_steps=60_000_000)
    (refused,) = result.words([image.labels["pages_back"] + image.symbols["KOFF"]])
    assert refused == 1, (refused, result.console[-300:])  # precondition
    ended = [(p, cause) for p, cause, _, _ in faults(result.console)]
    if child == "other":
        assert ended == [], result.console[-300:]
        assert result.code_of(1) == 0, result.console[-300:]
    else:
        assert ended == [(1, 8)], result.console[-300:]  # CAUSE_STORE_PAGE


# As above, but the other thread's fault is shallower: it maps 2 pages and
# raises the stack to 2 while the first fault's reserve of 3 is held and then
# refused. The first fault's page is not mapped, but its need shrank to 1,
# which there is room for (the fix review's finding, its test).
SHALLOWER = "V_USER - PAGE / 2 - 2 * PAGE + 1"  # need 2
SHALLOWER_MEANWHILE = DEEPER_MEANWHILE.replace(DEEP, SHALLOWER)


@pytest.mark.parametrize("harts", [2, 3])
def test_a_refused_fault_whose_need_shrank_meanwhile_goes_on(harts):
    assert SHALLOWER in SHALLOWER_MEANWHILE and DEEP not in SHALLOWER_MEANWHILE
    kernel = kernel_with("kernel-tryst.s", "k$pages.reserve:\n", REFUSE_SHALLOW)
    init = f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        {wait_for("s1")}
        {exit_with("zero")}
"""
    image = build(init, SHALLOWER_MEANWHILE, kernel=str(kernel))
    result = run_image(image, harts=harts, max_steps=60_000_000)
    (refused,) = result.words([image.labels["pages_back"] + image.symbols["KOFF"]])
    assert refused == 1, (refused, result.console[-300:])  # precondition
    ended = [(p, cause) for p, cause, _, _ in faults(result.console)]
    assert ended == [], result.console[-300:]
    assert result.code_of(1) == 0, result.console[-300:]


# The leaf look's true, which the test above no longer reaches (its other
# thread's raise comes before the refusal, so the re-read answers): the deep
# grow maps its pages and is then held before its raise, past the shallow
# fault's refusal, which finds PCB_STACK unchanged and its page mapped.
# The hold adds 10 to pages_back, so 11 says both patches ran.
HOLD_RAISE = f"""k$space.stack_to$3:
        li    t1, 4
        bne   s2, t1, 9f
        csrr  t1, time
        li    t2, {2 * GROW_HELD}
        add   t2, t1, t2
8:      csrr  t1, time
        blt   t1, t2, 8b
        la    t1, pages_back
        lw    t2, 0(t1)
        addi  t2, t2, 10
        sw    t2, 0(t1)
9:
"""


@pytest.mark.parametrize("harts", [2, 3])
def test_a_refused_fault_whose_page_is_mapped_but_not_yet_raised_goes_on(harts):
    kernel = kernel_with("kernel-tryst.s", "k$pages.reserve:\n", REFUSE_SHALLOW)
    tryst = kernel.parent / "kernel-tryst.s"
    text = tryst.read_text()
    assert text.count("k$space.stack_to$3:\n") == 1
    tryst.write_text(text.replace("k$space.stack_to$3:\n", HOLD_RAISE))
    init = f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        {wait_for("s1")}
        {exit_with("zero")}
"""
    image = build(init, DEEPER_MEANWHILE, kernel=str(kernel))
    result = run_image(image, harts=harts, max_steps=80_000_000)
    (count,) = result.words([image.labels["pages_back"] + image.symbols["KOFF"]])
    assert count == 11, (count, result.console[-300:])  # precondition: both ran
    ended = [(p, cause) for p, cause, _, _ in faults(result.console)]
    assert ended == [], result.console[-300:]
    assert result.code_of(1) == 0, result.console[-300:]


# A refused reserve that asks again gives back every page it took: after
# the child ends the free count is what it was, both when another thread's
# grow covered the need (no second reserve) and when it shrank it (a second,
# smaller one). (Review of d50c0885: the loop's `need <= have` return.)
@pytest.mark.parametrize("harts", [2, 3])
@pytest.mark.parametrize("child", ["covered", "shrank"])
def test_a_refused_fault_that_asks_again_loses_and_makes_no_page(harts, child):
    prog = {"covered": DEEPER_MEANWHILE, "shrank": SHALLOWER_MEANWHILE}[child]
    kernel = kernel_with("kernel-tryst.s", "k$pages.reserve:\n", REFUSE_SHALLOW)
    image = build(FREE_AROUND, prog, kernel=str(kernel))
    result = run_image(image, harts=harts, max_steps=60_000_000)
    (refused,) = result.words([image.labels["pages_back"] + image.symbols["KOFF"]])
    assert refused == 1, (refused, result.console[-300:])  # precondition
    assert result.code_of(1) == 0, result.console[-300:]
    assert result.code_of(0) == 0, result.console[-300:]  # free count as before
