"""Hot-plug: harts the platform adds join in, and harts it asks to go
hand their work back and leave. Events come at fixed times; user code
first runs at about time 93000, after the kernel has booted."""

import pytest

from tests.kernel import (
    GETPID_LOOP,
    SPAWN_BOTH,
    build,
    exit_with,
    kernel_with,
    run,
    run_image,
    start,
)
from tests.test_files import PUTN, said
from tests.test_harts import spin_then_hart

LONG = spin_then_hart(100_000)  # about 200000 steps of work each


def finished_on(result):
    return {result.code_of(1), result.code_of(2)}


@pytest.mark.parametrize("hart", [1, -1, 4, -4])
def test_a_plugged_in_hart_joins_and_takes_work(hart):
    result = run(SPAWN_BOTH, LONG, LONG, harts=1, plug=[(150_000, hart)])
    assert result.exit_code == 0
    assert f"trylobite: hart {hart} joined" in result.console
    assert finished_on(result) == {0, hart}


def test_a_hart_asked_to_go_hands_its_work_back_and_leaves():
    result = run(SPAWN_BOTH, LONG, LONG, harts=3, unplug=[(150_000, 1)])
    assert result.exit_code == 0
    assert "trylobite: hart 1 left" in result.console
    assert finished_on(result) <= {-1, 0}


def test_an_idle_hart_asked_to_go_leaves_at_once():
    # Init keeps hart 0 busy; harts -1 and +1 have nothing to do.
    init = """
        li    s0, 0
1:      addi  s0, s0, 1
        li    t0, 100000
        blt   s0, t0, 1b
        li    a0, SYS_EXIT
        li    a1, 0
        sys
    """
    result = run(init, harts=3, unplug=[(150_000, 1)])
    lines = result.console.splitlines()
    assert "trylobite: hart 1 left" in lines
    assert lines.index("trylobite: hart 1 left") < lines.index(
        "trylobite: process 0 exited with code 0"
    )


def test_a_hart_outside_the_middle_nine_is_not_started():
    result = run(SPAWN_BOTH, LONG, LONG, harts=1, plug=[(150_000, 5)])
    assert result.exit_code == 0
    assert "joined" not in result.console
    assert finished_on(result) == {0}


def test_a_removed_hart_can_come_back():
    # Hart 1 has stopped well before the plug at 300000 (it leaves at its
    # next pick), so this is a plain return; a plug while it still
    # leaves is the next test's. The work lasts past its return.
    longer = spin_then_hart(200_000)
    result = run(
        SPAWN_BOTH,
        longer,
        longer,
        harts=3,
        unplug=[(150_000, 1)],
        plug=[(300_000, 1)],
    )
    assert result.exit_code == 0
    lines = result.console.splitlines()
    left = lines.index("trylobite: hart 1 left")
    joined = lines.index("trylobite: hart 1 joined")
    assert left < joined


def test_a_hart_plugged_in_again_while_it_leaves_comes_back():
    # The plug comes 1000 ticks after the unplug, while hart 1 is still
    # leaving (2026-12-14 it had stopped by 160000 but not by 151000):
    # detrytus keeps the plug until the hart has stopped, then says it was
    # added, and the kernel starts it (#178). Before, the plug was dropped
    # and the hart stayed gone.
    longer = spin_then_hart(200_000)
    result = run(
        SPAWN_BOTH,
        longer,
        longer,
        harts=3,
        unplug=[(150_000, 1)],
        plug=[(151_000, 1)],
    )
    assert result.exit_code == 0
    lines = result.console.splitlines()
    left = lines.index("trylobite: hart 1 left")
    assert "trylobite: hart 1 joined" in lines, result.console
    assert left < lines.index("trylobite: hart 1 joined")


def test_an_event_wakes_hart_0_when_it_has_nothing_to_do():
    # Init leaves at once and one child keeps hart -1 busy, so hart 0 is
    # idle when hart 2 arrives: only the event can wake it to start hart 2.
    init = """
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        li    a0, SYS_EXIT
        li    a1, 0
        sys
    """
    # The plug must come once init is gone and before the child ends:
    # 2026-12-05 that was from about 60000 to 400000 at one build and to
    # 385000 at the next, a faster kernel, so it comes at 200000.
    result = run(init, LONG, harts=3, plug=[(200_000, 2)])
    lines = result.console.splitlines()
    assert lines.index("trylobite: process 0 exited with code 0") < lines.index(
        "trylobite: hart 2 joined"
    )  # precondition: hart 0 had nothing left to run
    assert result.exit_code == 0
    assert lines.index("trylobite: hart 2 joined") < lines.index(
        "trylobite: process 1 exited with code -1"
    )


def test_a_leaving_hart_wakes_another_for_its_process():
    # Init stays busy on hart 0, its child runs on hart -1, hart 1 waits.
    # When hart -1 leaves, it wakes hart 1 for the child. Hart 0's slice
    # ends about then too (the harts' timers run in step), and hart 0
    # waits for the lock already while hart 1 is still waking: which of
    # them takes the child depends on a few steps of timing, so either
    # may. Hart -1 must not.
    init = """
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        li    s0, 0
1:      addi  s0, s0, 1
        li    t0, 200000
        blt   s0, t0, 1b
        li    a0, SYS_EXIT
        li    a1, 0
        sys
    """
    result = run(init, LONG, harts=3, unplug=[(150_000, -1)])
    assert result.exit_code == 0
    assert "trylobite: hart -1 left" in result.console
    assert result.code_of(1) in {0, 1}


def test_a_hart_gone_before_it_was_started_can_join_later():
    # Added and asked to go at once, hart 1 is gone before hart 0 sees
    # either event. Plugged in again later, it must not find itself still
    # asked to leave.
    result = run(
        SPAWN_BOTH,
        LONG,
        LONG,
        harts=1,
        # The step matters: at a few, hart 0 takes the first event alone
        # and starts the hart before it sees the second (150,000 once the
        # process records grew by the users' ids).
        plug=[(160_000, 1), (210_000, 1)],
        unplug=[(160_000, 1)],
    )
    assert result.exit_code == 0
    # Once: it had gone when the first event was seen, and nothing started.
    assert result.console.count("trylobite: hart 1 joined") == 1
    assert "left" not in result.console
    assert finished_on(result) == {0, 1}


def test_a_hart_held_by_a_process_making_system_calls_still_leaves():
    # Three children ask for their pids forever, one on each hart. A hart
    # leaves only at a pick, so hart 1 goes only if its child's slice
    # ends though the child keeps entering the kernel.
    init = f"""{"".join(start(1) for _ in range(3))}
        li    a0, SYS_EXIT
        li    a1, 0
        sys
    """
    result = run(init, GETPID_LOOP, harts=3, unplug=[(150_000, 1)], max_steps=600_000)
    assert "trylobite: hart 1 left" in result.console


def test_a_hart_that_leaves_wakes_the_one_that_waited_for_it():
    # Init's child runs on hart -1 while init, kept busy on hart 0 till
    # then, waits for a message nobody sends; hart 0, with hart -1 awake,
    # leaves the verdict to it and waits (design 5.4). Hart -1 is asked to
    # go, and does once the child exits: it must wake hart 0 to decide, with
    # nothing queued. Else hart 0 sleeps until the next thing that could
    # wake it, the plug-in long after, and says deadlock only then. (Init
    # spins to 240000 so the child is not still waiting to be spawned.)
    init = f"""{start(1)}
1:      csrr  t0, time
        li    t1, 240000
        blt   t0, t1, 1b
        li    a0, SYS_RECV
        sys
    """
    events = {"unplug": [(250_000, -1)], "plug": [(3_000_000, -1)]}
    # The child exits soon after hart -1 is asked to go, inside one slice:
    # the hart goes at the pick that follows, with nothing to hand back.
    child = f"""
1:      csrr  t0, time
        li    t1, 252000
        blt   t0, t1, 1b
        li    a0, SYS_HART
        sys
        {exit_with("a0")}
    """
    result = run(init, child, harts=2, max_steps=5_000_000, **events)
    assert result.code_of(1) == -1  # the child did run on hart -1
    assert "trylobite: hart -1 left" in result.console
    assert "deadlock" in result.console, result.console[-300:]
    assert "trylobite: hart -1 joined" not in result.console, result.console[-300:]


def test_a_hart_removed_while_it_is_started_is_not_counted_awake():
    # Hart 1 is plugged in at 150000 and asked to go d ticks later. When the
    # unplug lands while hart 0 is inside harts::start (after its HC_STATE
    # look, before its CONTROL store), the platform removes the stopped hart
    # at once and the start does nothing: start still says it joined, but
    # the hart never runs, so it never leaves either. It must not stay
    # counted awake (nup), or stuck waits for it forever once init exits.
    # Where the window falls depends on the build: d = 130..250 without
    # checks, 1020..1200 with FSD_CHECKS=1 (MEASURED 2026-12-29 at
    # e4f95119), so the sweep runs until the hart has run (joined and left)
    # rather than to a fixed d, and asserts it passed through the window.
    init = """
1:      csrr  t0, time
        li    t1, 400000
        blt   t0, t1, 1b
        li    a0, SYS_EXIT
        li    a1, 0
        sys
    """
    seen = set()
    for d in range(0, 5000, 20):
        r = run(
            init,
            harts=1,
            plug=[(150_000, 1)],
            unplug=[(150_000 + d, 1)],
            max_steps=3_000_000,
        )
        state = ("hart 1 joined" in r.console, "hart 1 left" in r.console)
        seen.add(state)
        assert r.exit_code == 0, (d, state, r.console[-300:])
        assert "all processes exited" in r.console, (d, state, r.console[-300:])
        if state == (True, True):
            break
    # Before the plug is seen, inside the window, and after the hart ran.
    assert seen == {(False, False), (True, False), (True, True)}, seen


@pytest.mark.parametrize("hart", [4, -4])
def test_the_ends_of_the_middle_nine_are_woken_for_work(hart):
    # The hart has waited since it joined when the work is made, and nothing
    # but its doorbell wakes it.
    init = f"""
        li    t1, 300000
1:      csrr  t0, time
        blt   t0, t1, 1b
{SPAWN_BOTH}"""
    result = run(init, LONG, LONG, harts=1, plug=[(150_000, hart)])
    assert finished_on(result) == {0, hart}


def test_a_hart_that_goes_while_it_works_was_not_one_that_waited():
    # Hart -1 is asked to go in the middle of the first child. If it were
    # counted out of those that wait for work, hart 1, which joins later and
    # does wait, would not count, and nobody would ring it for the second.
    def spin(until: int) -> str:
        return f"""
        li    t1, {until}
1:      csrr  t0, time
        blt   t0, t1, 1b"""

    init = f"{start(1)}{spin(400_000)}{start(2)}{spin(700_000)}\n{exit_with('zero')}"
    first = f"{spin(200_000)}\n{exit_with('zero')}"
    hotplug = {"unplug": [(150_000, -1)], "plug": [(300_000, 1)]}
    result = run(init, first, spin_then_hart(), harts=2, **hotplug)
    assert "trylobite: hart -1 left" in result.console
    assert result.code_of(2) == 1


def test_a_hart_outside_the_middle_nine_goes_without_a_trace():
    # It has no entry in the tables: the word after the last one of leaving
    # is irq_armed, and a machine that thinks a device armed never says that
    # everyone waits for ever.
    init = """
        li    t1, 300000
1:      csrr  t0, time
        blt   t0, t1, 1b
        li    a0, SYS_RECV
        sys
"""
    events = {"plug": [(120_000, 5)], "unplug": [(200_000, 5)]}
    result = run(init, harts=1, max_steps=2_000_000, **events)
    assert "deadlock" in result.console, result.console[-300:]


def test_a_hart_that_comes_back_counts_its_time_from_then():
    # Hart -1 runs a child, then waits for work until it goes at 150,000, and
    # again from its return at 400,000: what hartinfo says it spent is of its
    # second stay, and no more than that has lasted.
    def look(at: str) -> str:
        return f"""
        li    a0, SYS_HARTINFO
        li    a1, -1
        la    a2, {at}
        sys"""

    def spin(until: int) -> str:
        return f"""
        li    t1, {until}
1:      csrr  t0, time
        blt   t0, t1, 1b"""

    init = f"""
        .gp   USER_GP
{start(1)}
{spin(140_000)}
{look("before")}
{spin(600_000)}
{look("after")}
        li    a1, 1                    # a1: which check failed, 0 for none
        lw    t0, before + HI_IDLE
        blez  t0, 9f                   # it had waited before it went
        lw    t0, before + HI_USER
        blez  t0, 9f                   # ... and had run the child
        li    a1, 2
        lw    t0, after + HI_STARTED
        li    t1, 400000
        blt   t0, t1, 9f
        li    a1, 3
        lw    t1, after + HI_TIME
        sub   t1, t1, t0               # t1: how long it has been back
        lw    t2, after + HI_USER
        lw    t3, after + HI_IDLE
        add   t2, t2, t3
        blt   t1, t2, 9f
        li    a1, 0
9:      li    a0, SYS_EXIT
        sys
        .align 1
before: .words HARTINFO / 3
after:  .words HARTINFO / 3
"""
    child = f"{spin(125_000)}\n{exit_with('zero')}"
    hotplug = {"unplug": [(150_000, -1)], "plug": [(400_000, -1)]}
    result = run(init, child, harts=2, **hotplug)
    assert "trylobite: hart -1 joined" in result.console
    assert result.code_of(0) == 0, result.console


# Hart 0 holds K for a long while just after it starts a plugged-in hart,
# so the new hart waits at ksecondary for K, before it has any process. The
# events take no K since C3, so K is taken here before them, as the trap
# took it before (its wait hart 0's).
DELAY = """        li    a0, 0
        call  krelock
        call  k$hotplug_events
        li    t0, 30000
7:      addi  t0, t0, -1
        bnez  t0, 7b
        call  klock_give
"""


def spin(until: int) -> str:
    return f"""
        li    t1, {until}
1:      csrr  t0, time
        blt   t0, t1, 1b"""


def test_a_starting_harts_wait_is_no_process():
    # A hart that starts waits for K with no process: the wait is its own
    # (HI_LOCK), not the first process it resumes. Hart 0's events, slowed,
    # hold K while hart 1 joins at 150,000; init and child 1 spin with no
    # system calls, and hart 1's first pick takes whichever is ready. So
    # hart 1's HI_LOCK is that long wait, and the processes' PI_LOCK
    # together hold none of it, whichever was picked.
    init = f"""
        .gp   USER_GP
{start(1)}
{spin(600_000)}
        li    s1, 0
2:      li    a0, SYS_PROC
        mv    a1, s1
        la    a2, pinfo
        sys
        lw    a0, pinfo + PI_LOCK
        call  putn
        lw    a0, pinfo + PI_SYS
        call  putn
        addi  s1, s1, 1
        li    t0, 2
        bne   s1, t0, 2b
        li    a0, SYS_HARTINFO
        li    a1, 1
        la    a2, hinfo
        sys
        lw    a0, hinfo + HI_LOCK
        call  putn
        li    a1, 0
        li    a0, SYS_EXIT
        sys
        .align 1
pinfo:  .words PROCINFO / 3
hinfo:  .words HARTINFO / 3
{PUTN}
"""
    child = f"""{spin(700_000)}
        li    a1, 0
        li    a0, SYS_EXIT
        sys
"""
    kernel = kernel_with("trap.s", "        call  k$hotplug_events\n", DELAY)
    image = build(init, child, kernel=str(kernel))
    r = run_image(image, harts=1, plug=[(150_000, 1)], max_steps=4_000_000)
    assert "trylobite: hart 1 joined" in r.console, r.console
    n = said(r)
    assert len(n) == 5, r.console
    procs, hart1 = [tuple(n[i : i + 2]) for i in range(0, 4, 2)], n[4]
    # The precondition: hart 1 waited long as it started (61,197 ticks,
    # MEASURED, detrytus a193b20, 2026-12-27). Not more than both PI_SYS:
    # the slowed events run in init's trap, so init's grows with it.
    assert hart1 > 30_000, (procs, hart1)
    assert sum(lock for lock, _ in procs) < hart1 // 10, (procs, hart1)
    for lock, sys_ in procs:
        assert 0 <= lock <= sys_, (procs, r.console[-400:])


# pick looks at leaving without SCHED, before k$pick, and ask_to_leave rings
# only a hart on the idle list: a hart asked to go between the look and
# idle's insert would never be rung, so idle looks again in its hold (kernel/
# sched.s). Hart -1's first pick, at boot, is held between the look and
# k$pick (pick_hold) as hart -1 is asked to go, and finds nothing to run:
# init spins elsewhere, and its child blocks in recv. Hart -1 must leave
# then, not when the child's kill next rings an idle hart: init says "late"
# just before it kills the child. Timing, MEASURED
# 2026-12-31: every pick but hart 0's holds 400,000 ticks (khold_ticks),
# and hart -1's first, at boot, held over [20,811, 420,825] plain and
# [24,097, 424,111] checked; an ask at any of 100,000 to 400,000 came by
# the window in both. The precondition below, late_leaves, says whether it
# still does.
PICK_HELD = 400_000
UNPLUG_AT = 200_000
LATE_AT = 3_000_000


@pytest.mark.parametrize("harts", [3], indirect=True)
def test_a_hart_asked_to_go_as_it_goes_idle_still_leaves():
    child = """
        li    a0, SYS_RECV             # nobody sends: only the kill ends it
        sys
        j     ."""
    init = f"""
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
1:      csrr  t0, time
        li    t1, {LATE_AT}
        blt   t0, t1, 1b
        la    a1, late
        li    a0, SYS_PUTS
        sys
        li    a0, SYS_KILL
        mv    a1, s1
        li    a2, FOR_SELF
        li    a3, SIGKILL
        sys
        li    a0, SYS_WAIT
        mv    a1, s1
        sys
        li    a0, SYS_EXIT
        li    a1, 0
        sys
late:   .string "late\\n"
"""
    kernel = kernel_with(
        "data.s", "pick_hold: .word 0", f"pick_hold: .word {PICK_HELD}"
    )
    image = build(init, child, kernel=str(kernel))
    result = run_image(image, harts=3, unplug=[(UNPLUG_AT, -1)], max_steps=100_000_000)
    assert result.exit_code == 0, result.console
    lines = result.console.splitlines()
    (late,) = result.words([image.labels["late_leaves"] + image.symbols["KOFF"]])
    assert "trylobite: hart -1 left" in lines, (late, result.console)
    assert lines.index("trylobite: hart -1 left") < lines.index("late"), (
        late,
        result.console,
    )
    assert late == 1, late  # precondition: it came by the window
