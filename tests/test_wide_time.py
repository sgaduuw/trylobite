"""The clock past +H27 (detrytus#94, #95). `time` counts in 54 trits,
read as two words, timeh x 3^27 + time, and every time the kernel keeps
is two words too: the timer's slices, sleep's and alarm's times
(docs/decisions/2026-12-04-times-are-two-words.md).
Once the low word has passed the
largest word, +H27 (3,812,798,742,493 ticks, some 44 days of idle time
at a microsecond a tick), a one-word compare value is in the past for
good and a one-word deadline reads as long gone.

Each test sleeps the machine to just short of +H27 first, which the
emulator's idle skip makes cheap: in two sleeps, so that the second
wakes close to its time (the first pick after a long idle catches up
the load averages)."""

from tests.kernel import CHECKED, run
from tests.test_files import L, report, said
from tests.test_ip import OURS, RBUF, ip_call, ping
from tests.test_ip import run as ip_run

H27 = (3**27 - 1) // 2
QUANTUM = L["QUANTUM"]


EXIT_0 = """
        li    a0, SYS_EXIT
        li    a1, 0
        sys"""


def sleep_until(time: int) -> str:
    """sleep(time) for a time within a word: a high word of 0."""
    return f"""
        li    a1, {time}
        li    a2, 0
        li    a0, SYS_SLEEP
        sys"""


def cross(lead: int) -> str:
    """Sleep until lead ticks short of +H27."""
    return sleep_until(H27 - 1_000_000) + sleep_until(H27 - lead)


def now(low: str, high: str) -> str:
    """The clock in low and high, its two words read so that they agree
    (detrytus isa.md 8.2). Clobbers t6."""
    return f"""
1:      csrr  {high}, timeh
        csrr  {low}, time
        csrr  t6, timeh
        bne   {high}, t6, 1b"""


def later(low: str, high: str, ticks: int) -> str:
    """The time in low and high moved ticks on (less than a word), the
    low word's wrap carried into the high. Clobbers t6."""
    return f"""
        li    t6, {ticks}
        add   t6, {low}, t6
        bge   t6, {low}, 1f
        addi  {high}, {high}, 1
1:      mv    {low}, t6"""


def before(low: str, high: str, dlow: str, dhigh: str, label: str) -> str:
    """Go to label if the time low, high is before dlow, dhigh: the high
    words decide, and only when they are equal the low."""
    return f"""
        blt   {high}, {dhigh}, {label}
        bgt   {high}, {dhigh}, 1f
        blt   {low}, {dlow}, {label}
1:"""


def test_the_timer_keeps_its_slices_past_h27():
    # Init spins from three slices short of +H27 to three past it: some
    # six slices, each ended by one timer interrupt (5 were counted, on
    # one hart and on three). A slice armed as one word is in the past
    # once the clock passes +H27, so the timer is pending for good and
    # every return to user mode traps again. A slice armed in the last
    # QUANTUM before +H27 must carry into the high word (slice_end), or
    # it too is in the past and the hart traps until the clock crosses
    # (16 interrupts with the carry taken out). (Granny's probe.)
    init = f"""
        .gp   USER_GP
{sleep_until(H27 - 1_000_000)}
{sleep_until(H27 - 3 * QUANTUM)}
{now("s0", "s1")}
{later("s0", "s1", 6 * QUANTUM)}
2:
{now("t0", "t1")}
{before("t0", "t1", "s0", "s1", "2b")}
        li    a1, 0
        li    a0, SYS_EXIT
        sys
"""
    result = run(init, max_steps=3_000_000)
    assert result.exit_code == 0, result.console[-300:]
    assert result.ticks() <= 9, result.ticks()


def test_a_sleeper_beside_a_busy_process_wakes_before_a_slice_past_h27():
    # One hart. Init starts a spinner (spawn takes some 75,000 ticks),
    # sleeps beside it until 6,000 ticks short of +H27, then until 2,000
    # short. The spinner's next slice then ends past +H27, a high word of
    # 1 against the sleeper's 0, so only the high words say the sleeper
    # comes first (resume, kernel/trap.s); picking the slice wakes init
    # some 6,000 ticks late. Each wake must come within `late`. Measured
    # 2026-12-30 (#234, C1b): the second wake comes 989 ticks late, and
    # 2,531 with checks (FSD_CHECKS), whose trap path is the longer; with
    # resume deciding by the low words alone, 6,489 and 5,547. Main had
    # come 2,480 late with checks, 20 inside QUANTUM / 4, which stays the
    # bound without them.
    late = 4_000 if CHECKED else QUANTUM // 4

    def sleep(until: int) -> str:
        return f"""
        li    s0, {until}
        mv    a1, s0
        li    a2, 0                    # the time's high word
        li    a0, SYS_SLEEP
        sys
        csrr  s1, time
        sub   s1, s1, s0               # how late it woke (a length)
        li    t0, {late}
        bge   s1, t0, 9f"""

    init = f"""
        .gp   USER_GP
{cross(200_000)}
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
{sleep(H27 - 6_000)}
{sleep(H27 - 2_000)}
        li    a1, 0
        j     8f
9:      li    a1, 99                   # woke late
8:      mv    s2, a1
        li    a0, SYS_KILL
        li    a3, SIGKILL
        li    a1, 1
        li    a2, FOR_SELF
        sys
        mv    a1, s2
        li    a0, SYS_EXIT
        sys
"""
    spin = "1:      j     1b"
    result = run(init, spin, harts=1, max_steps=3_000_000)
    assert result.code_of(0) == 0, result.console[-300:]


def test_a_sleep_that_ends_just_short_of_h27_ends():
    # Five ticks short: the clock's low word has wrapped by the time the
    # kernel asks whether the sleeper is due, so it reads as below the
    # sleeper's, and only the high words, 1 against 0, say it is.
    result = run(f"        .gp   USER_GP\n{cross(5)}\n{EXIT_0}", max_steps=3_000_000)
    assert result.exit_code == 0, result.console[-300:]


def test_info_and_hartinfo_say_the_clocks_high_word_past_h27():
    # Hart 1 goes and comes back shortly before +H27, and then waits for
    # work across it, or runs init across it if it picks init up (MEASURED
    # 2026-12-31: since C3 it may, 666,523 ticks of user time): either
    # stretch counts in full, so its time is what it waited and ran, but for
    # a little kernel. Hart 2 joins past it, and its start has a high word
    # too.
    def look(hart: int, at: str) -> str:
        return f"""
        li    a0, SYS_HARTINFO
        li    a1, {hart}
        la    a2, {at}
        sys"""

    def spin(ticks: int) -> str:
        return f"""
        csrr  t0, time
        li    t1, {ticks}
2:      csrr  t2, time
        sub   t2, t2, t0
        blt   t2, t1, 2b"""

    program = report(
        cross(200_000),
        look(1, "before"),
        spin(700_000),
        look(1, "after"),
        "li    a0, SYS_INFO\n        la    a1, info\n        sys",
        "lw    a0, info + SI_TIMEH",
        "lw    a0, before + HI_TIMEH",
        "lw    a0, after + HI_TIMEH",
        "lw    a0, after + HI_STARTEDH",
        look(2, "joined"),
        "lw    a0, joined + HI_STARTEDH",
        """
        lw    t0, after + HI_IDLE
        lw    t1, before + HI_IDLE
        sub   t0, t0, t1               # what it waited in between,
        lw    t1, after + HI_USER
        add   t0, t0, t1               # and ran,
        lw    t1, before + HI_USER
        sub   t0, t0, t1
        lw    t1, after + HI_TIME
        lw    t2, before + HI_TIME
        sub   a0, t1, t2
        sub   a0, a0, t0               # ... and what it did neither""",
        data="""
        .align 1
info:   .words SYSINFO / 3
before: .words HARTINFO / 3
after:  .words HARTINFO / 3
joined: .words HARTINFO / 3
""",
    )
    result = run(
        program,
        harts=3,
        unplug=[(H27 - 900_000, 1)],
        plug=[(H27 - 600_000, 1), (H27 + 300_000, 2)],
    )
    *said_, busy = said(result)
    assert said_ == [0, 0, 0, 0, 0, 1, 0, 1, 0, 0, 1], result.console
    # The kernel's own time is not counted apart (hartinfo has no field for
    # it): 35,073 ticks of it in the 700,000, MEASURED 2026-12-31, with init
    # on hart 1. A stretch lost or wrapped at +H27 is most of the 700,000.
    assert 0 <= busy < 70_000, busy


def test_a_sleep_across_and_past_h27_lasts_its_length():
    # One sleep starts short of +H27 and ends past it, so its time has a
    # high word of 1; another starts past +H27 and is long enough that
    # the step limit holds only if the hart waits for it by skipping the
    # idle time. Each must wake no earlier than its time, and within a
    # slice: the pick that wakes it may first take a sample of the load,
    # a walk of the table some 6,000 ticks long. (The sleeps stay under
    # a LOAD_PERIOD: one that long is late by a sample for each period.)
    def sleep(ticks: int) -> str:
        return f"""
{now("s0", "s1")}
{later("s0", "s1", ticks)}
        mv    a1, s0
        mv    a2, s1
        li    a0, SYS_SLEEP
        sys
{now("s2", "s3")}
        li    a0, 1                    # 1: woke early
{before("s2", "s3", "s0", "s1", "8f")}
{later("s0", "s1", QUANTUM)}
        li    a0, 2                    # 2: woke late
{before("s0", "s1", "s2", "s3", "8f")}
        li    a0, 0
8:"""

    program = report(
        cross(100_000) + "\n        csrr  a0, timeh",
        sleep(1_000_000),
        "        csrr  a0, timeh",
        sleep(4_000_000),
    )
    # Short of +H27 at first, so the first sleep is across it.
    result = run(program, max_steps=3_000_000)
    assert said(result) == [0, 0, 1, 0]
    # The limit is the bound, so it holds with checks too, whose runs get
    # more steps (CHECKED_STEPS): 189,357 there and 110,633 without
    # (measured 2026-12-28), and a hart that spins takes 5,000,000.
    assert result.steps is not None and result.steps < 3_000_000


def test_an_alarm_set_past_h27_rings_on_time():
    # Init catches SIGALRM and sets an alarm 300 ticks away, once at boot
    # and once past +H27, yielding until its handler has run; starting
    # the handler costs the same both times, but for where in the loop the
    # time comes, so either may be a little the later. An alarm whose time has a
    # high word is no alarm at all to a kernel that reads one word.
    # One hart, so that nothing else delays the handler: its run under
    # the 3harts parameter repeats the 1hart one, as test_sysinfo.py's
    # alarm_lateness tests do, rather than show up as a skip.
    def lateness() -> str:
        return f"""
        sw    zero, a_low
        sw    zero, a_high
{now("s0", "s1")}
{later("s0", "s1", 300)}
        mv    a1, s0
        mv    a2, s1
        li    a3, ALARM_SIGNAL
        li    a0, SYS_ALARM
        sys
3:      li    a0, SYS_YIELD
        sys
        lw    t0, a_high
        beqz  t0, 3b
        lw    a0, a_low
        sub   a0, a0, s0               # how late it rang, in ticks: the
                                       # low words' difference, wrapped"""

    program = report(
        """
        li    a0, SYS_SIGACTION
        li    a1, SIGALRM
        li    a2, SIG_CATCH
        la    a3, a_h
        sys""",
        lateness(),
        cross(100_000)
        + """
4:      csrr  a0, timeh                # past +H27
        beqz  a0, 4b""",
        lateness(),
        data=f"""
a_h:
{now("t0", "t1")}
        sw    t0, a_low
        addi  t1, t1, 1                # 0 until it rings
        sw    t1, a_high
        li    a0, SYS_SIGRETURN
        sys
        .align 1
a_low:  .word 0
a_high: .word 0
""",
    )
    _, calm, crossed, late = said(run(program, harts=1, max_steps=3_000_000))
    assert crossed == 1
    assert calm >= 0 and late >= 0, (calm, late)
    assert abs(late - calm) < QUANTUM // 4, (calm, late)


def test_the_ip_servers_time_limits_hold_past_h27():
    # Past +H27, a receive nobody sends to and a ping nobody answers
    # (10.0.0.9 is on the network, but nobody answers ARP for it) each
    # run out of time when their limits say, millions of ticks on, which
    # the machine waits out by skipping its idle time. A limit kept in
    # one word sets the IP server's alarm in the past, so it rings at
    # once and is set in the past again: the server spins through every
    # tick of the wait, and the step limit runs out. First, a receive set
    # short of +H27 whose limit falls past it must last its 200,000
    # ticks: the limit's low word wraps, and ip_later carries.
    wait = 4_000_000
    result = ip_run(
        report(
            cross(100_000),
            ip_call("IP_BIND", 4000),
            "        csrr  s5, time\n        csrr  s6, timeh"
            + ip_call("IP_RECEIVE", "rbuf", 1600, 200_000),
            "        mv    a0, s6                   # 0: it started short of +H27",
            """
        csrr  t0, time
        sub   t0, t0, s5               # how long it waited (a length)
        li    t1, 200000
        li    a0, 0                    # 0: it ended early
        blt   t0, t1, 1f
        li    a0, 1
1:""",
            "        csrr  a0, timeh",
            ip_call("IP_RECEIVE", "rbuf", 1600, wait),
            ping(OURS + 7, wait=wait),
            ping(OURS),
            data=RBUF,
        ),
        max_steps=6_000_000,
    )
    # As the sleep's, above: 533,393 with checks and 315,336 without.
    assert result.steps is not None and result.steps < 6_000_000
    timedout = L["E_TIMEDOUT"]
    assert said(result) == [0, 4000, timedout, 0, 1, 1, timedout, timedout, 1], (
        result.console
    )


def test_an_alarm_set_short_of_h27_rings_past_it():
    program = report(
        """
        li    a0, SYS_SIGACTION
        li    a1, SIGALRM
        li    a2, SIG_CATCH
        la    a3, a_h
        sys""",
        cross(60_000) + "\n        csrr  a0, timeh",
        f"""
{now("s0", "s1")}
{later("s0", "s1", 100_000)}
        mv    a1, s0
        mv    a2, s1
        li    a3, ALARM_SIGNAL
        li    a0, SYS_ALARM
        sys
{sleep_until(H27 - 20_000)}            # whose end looks at the alarms
3:      li    a0, SYS_YIELD
        sys
        lw    t0, a_rang
        beqz  t0, 3b
        lw    a0, a_low
        sub   a0, a0, s0               # how late, the low words' difference""",
        "mv a0, s1",
        data=f"""
a_h:
{now("t0", "t1")}
        sw    t0, a_low
        li    t1, 1
        sw    t1, a_rang
        li    a0, SYS_SIGRETURN
        sys
        .align 1
a_low:  .word 0
a_rang: .word 0
""",
    )
    _, short, late, due = said(run(program, harts=1, max_steps=3_000_000))
    assert (short, due) == (0, 1)
    assert 0 <= late < QUANTUM, late
