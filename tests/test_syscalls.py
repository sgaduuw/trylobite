"""The system calls' dispatch, and the small calls with no subsystem of their
own: which numbers are calls, what the smallest give, puts, exit and the clocks
(test_clock.py has more of those)."""

import pytest

from tests.kernel import DONE, join, run, thread, wait_for
from tests.test_clock import CLOCK_STEPS, NOW, spawn_wait, step
from tests.test_files import L, report, said

LAST_CALL = max(n for name, n in L.items() if name.startswith("SYS_"))
MICROS = 1_000_000
# An init that starts program 1 and waits for it: a child of init's.
STARTER = f"{spawn_wait(1)}\n        {DONE}"


def call(number: int | str, *args: int | str) -> str:
    loads = "".join(f"li a{i}, {a}\n        " for i, a in enumerate(args, 1))
    return f"{loads}li a0, {number}\n        sys"


# --- the numbers ----------------------------------------------------------------


@pytest.mark.parametrize("number", (-1, 9, 11, 12, 14, LAST_CALL + 1, 10**12))
def test_a_number_that_is_no_call_is_refused(number):
    result = run(report(call(number), call("SYS_GETPID")))
    assert said(result) == [L["E_NOCALL"], 0], result.console


def test_the_smallest_calls_give_0():
    result = run(report(call("SYS_PUTC", "'!'", "'?'"), call("SYS_YIELD")))
    assert "!0 0 " in result.console and "?" not in result.console, result.console


def test_putc_takes_a_whole_word():
    # Not its low 32 bits, which are an A's.
    big = run(report(call("SYS_PUTC", 2**32 + ord("A")))).after_boot
    assert "A" not in big and "0 " in big, big


# A thread of process 0, a program of init's image, whose numbers those of its
# process are not.
def test_a_threads_process_is_what_getpid_and_exit_name():
    client = report(
        f"{thread('worker')}\n        mv    s0, a0",
        join("s0"),
        data=f"""
worker: {call("SYS_GETPID")}
        mv    s1, a0
        call  putn
        {call("SYS_EXIT", 5)}
""",
    )
    result = run(client)
    tid, pid = said(result)[:2]
    assert tid != 0 and pid == 0, result.console
    assert "trylobite: process 0 exited with code 5\n" in result.console


@pytest.mark.parametrize("code", (0, -7, 2**31, -(2**31) - 1, 10**12 - 1))
def test_exit_says_any_code_whole_and_the_parent_gets_it(code):
    init = report(
        f"{call('SYS_SPAWN', 1)}\n        mv    s0, a0",
        f"{wait_for('s0')}\n        mv    s1, a1",
        "mv    a0, s1",
    )
    result = run(init, call("SYS_EXIT", code))
    assert said(result) == [1, L["WAIT_EXITED"], code], result.console
    assert f"trylobite: process 1 exited with code {code}\n" in result.console


# --- puts -----------------------------------------------------------------------

LEFT = L["V_BLOCK"] + L["PAGE"] // 2  # a window's last tryte


def test_puts_goes_on_into_the_next_page_and_stops_where_nothing_is():
    # Two windows, side by side: a string over the end of the first, then one with
    # no 0 at the end of the second, where the memory ends.
    second = LEFT + L["PAGE"]
    lay = f"""
        li    a0, SYS_WINDOW
        li    a1, 0
        sys
        li    a0, SYS_WINDOW
        li    a1, 1
        sys
        li    t0, {LEFT - 2}
        la    t1, word
        li    t2, 6
1:      lt    t3, 0(t1)
        st    t3, 0(t0)
        addi  t0, t0, 1
        addi  t1, t1, 1
        addi  t2, t2, -1
        bnez  t2, 1b
        li    t0, {second - 1}
        li    t1, 'y'
        st    t1, 0(t0)
        st    t1, 1(t0)"""
    program = report(
        lay,
        call("SYS_PUTS", LEFT - 2),
        call("SYS_PUTS", second - 1),
        call("SYS_PUTS", second + 1),
        data='word: .string "abcde"',
    )
    console = run(program).console
    # What was there of the second is printed, and that is 0.
    assert f"abcde0 yy0 {L['E_RANGE']} " in console, console


def test_a_thread_puts_from_its_processs_memory():
    client = report(
        f"{thread('worker')}\n        mv    s0, a0",
        join("s0"),
        data=f"""
worker: la    a1, word
        {call("SYS_PUTS")}
        mv    a1, a0
        li    a0, SYS_TEXIT
        sys
word:   .string "from a thread;"
""",
    )
    result = run(client)
    assert "from a thread;" in result.console, result.console


# --- the clocks -----------------------------------------------------------------


def test_the_clocks_microseconds_stay_below_a_second():
    # Each round sets the clock, by the time it last read, to what its next
    # reading makes a second exactly, give or take: the round's number moves it a
    # microsecond at a time over every moment near one, 600 either side. How
    # long a round takes from one reading to the next is measured first, the
    # least of five, as a checked kernel's call path is longer and any change
    # to it moves it: guessed, it put every round past the second (#463).
    child = f"""
        .gp   USER_GP
        li    s8, 5                  # rounds to measure one by
        li    s3, {MICROS}           # the least seen
8:      {call("SYS_CLOCK")}
        mv    s4, a1
        li    a2, 0                  # a step of nothing, as a round's
        li    a1, 0
        li    a0, SYS_STEPCLOCK
        sys
        {call("SYS_CLOCK")}
        sub   t0, a1, s4
        bge   t0, s3, 9f
        mv    s3, t0
9:      addi  s8, s8, -1
        bnez  s8, 8b
        li    t0, {MICROS - 600}
        sub   s3, t0, s3             # s3: the second less 600 and the round
        li    s8, 1200               # rounds
        li    s5, 0                  # the largest seen
        li    s6, 0                  # rounds that carried
        li    s7, 0                  # seconds they carried to
1:      {call("SYS_CLOCK")}
        mv    s4, a0
        sub   a2, s3, a1
        add   a2, a2, s8             # to a second less 600, and the round
        li    a1, 0
        li    a0, SYS_STEPCLOCK
        sys
        {call("SYS_CLOCK")}
        bge   s5, a1, 2f
        mv    s5, a1
2:      li    t0, {MICROS // 2}
        bge   a1, t0, 3f
        addi  s6, s6, 1
        sub   a0, a0, s4
        add   s7, s7, a0
3:      addi  s8, s8, -1
        bnez  s8, 1b
        mv    a0, s5
        call  putn
        mv    a0, s6
        call  putn
        mv    a0, s7
        call  putn
        {DONE}
"""
    child += report().split("sys\n", 1)[1]  # its putn
    result = run(STARTER, child, clock=NOW)
    largest, carried, seconds = said(result)[:3]
    # Every moment near the second was read, before it and after, but for
    # a round a timer interrupt lands in: it reads a little later, and the
    # one due to read MICROS - 1 then carries (B1's checked kernel moved the
    # interrupts onto it). Interrupts come some 7 rounds apart, so the
    # largest is at most two short of the second, and never reaches it.
    assert 0 < carried < 1200, result.console
    assert MICROS - 3 <= largest < MICROS, result.console
    # Each that carried was in the next second.
    assert seconds == carried, result.console


def test_stepclock_takes_less_than_a_second_of_microseconds_either_way():
    child = report(
        step(0, -MICROS),
        step(0, MICROS),
        step(0, 1 - MICROS),
        step(0, MICROS - 1),
        *CLOCK_STEPS,
    )
    result = run(STARTER, child, clock=NOW)
    low, high, back, on, seconds, micros = said(result)[:6]
    assert (low, high, back, on) == (L["E_INVAL"], L["E_INVAL"], 0, 0)
    assert 0 <= seconds - NOW <= 2 and 0 <= micros < MICROS, result.console


def test_a_thread_of_inits_child_may_step_the_clock():
    child = report(
        f"{thread('worker')}\n        mv    s0, a0",
        f"{join('s0')}\n        mv    a0, a1",
        data=f"""
worker: {step(1, 0)}
        mv    a1, a0
        li    a0, SYS_TEXIT
        sys
""",
    )
    result = run(STARTER, child, clock=NOW)
    assert said(result)[1] == 0, result.console


def test_the_boot_moves_with_the_clock():
    # 0.9 seconds and 0.1 more are a second and no microseconds: the boot moves by
    # the one the clock's seconds moved by, and back.
    booted = """
        li    a0, SYS_INFO
        la    a1, buf_w
        sys
        lw    a0, SI_BOOTED(a1)"""
    child = report(
        booted,
        step(0, 900_000),
        step(0, 100_000),
        booted,
        step(0, -100_000),
        booted,
        data="        .align 1\nbuf_w: .words SYSINFO / 3",
    )
    result = run(STARTER, child, clock=NOW)
    first, _, _, on, _, back = said(result)[:6]
    assert (on - first, back - first) == (1, 0), result.console


def test_random_gives_32_bits():
    result = run(report(*[call("SYS_RANDOM")] * 32))
    drawn = said(result)[:32]
    assert all(0 <= n < 2**32 for n in drawn), drawn
    # Each half is missed by all 32 once in 4,000,000,000 runs.
    assert any(n >= 2**31 for n in drawn) and any(n < 2**31 for n in drawn)
