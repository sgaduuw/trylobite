"""Where a process's time goes: proc's PI_ time words (SYS_PROC) and
hartinfo's HI_LOCK (docs/kernel.md, Processes)."""

import re

import pytest

from tests.kernel import ROOT, build, kernel_with, run, run_image
from tests.test_files import PUTN, L, said

# The words proc gives about time, in the order init prints them.
WORDS = ["STATE", "TIME", "CPU", "SYS", "READY", "IDLE", "CALL", "FUTEX", "OTHER"]
STATES = WORDS[2:]  # every tick of a slot's life is in one of these
SPIN = 100_000  # rounds the child spins for, two instructions each
NAP = 20_000  # ticks init sleeps between two looks at the child
SLEEP = 50_000  # ticks the child sleeps for


def nap(ticks: int) -> str:
    return f"""
        csrr  a1, time
        li    t0, {ticks}
        add   a1, a1, t0
        li    a2, 0                    # the time's high word
        li    a0, SYS_SLEEP
        sys"""


def look() -> str:
    """proc(s1) into pinfo."""
    return """
        li    a0, SYS_PROC
        mv    a1, s1
        la    a2, pinfo
        sys"""


def show() -> str:
    """Look at the child and print the words of WORDS."""
    prints = "".join(
        f"\n        lw    a0, pinfo + PI_{w}\n        call  putn" for w in WORDS
    )
    return look() + prints


def until(state: str, label: str) -> str:
    """Nap until the child is in `state`."""
    return f"""
{label}:{nap(2_000)}
        {look()}
        lw    t0, pinfo + PI_STATE
        li    t1, {state}
        bne   t0, t1, {label}b"""


# The child spins, sleeps, spins again, calls init, and once init has
# answered waits in receive for ever (the second spin ends in the trap of
# its call, so a reading that counted it twice would show); init looks
# at it twice in its call and twice in its receive, and once just after
# it starts.
CHILD = f"""
        .gp   USER_GP
        li    s1, {SPIN}
1:      addi  s1, s1, -1
        bnez  s1, 1b
        {nap(SLEEP)}
        li    s1, {SPIN}
5:      addi  s1, s1, -1
        bnez  s1, 5b
        li    a0, SYS_CALL
        li    a1, 0
        sys
2:      li    a0, SYS_RECEIVE
        sys
        j     2b
"""

INIT = f"""
        .gp   USER_GP
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        {show()}
        {until("ST_CALL", "1")}
        {show()}
        {nap(NAP)}
        {show()}
3:      li    a0, SYS_RECEIVE          # its call
        sys
        bne   a0, s1, 3b
        mv    a1, a0
        li    a0, SYS_REPLY
        li    a2, 0
        sys
        {until("ST_RECEIVE", "4")}
        {show()}
        {nap(NAP)}
        {show()}
        li    a1, 0
        li    a0, SYS_EXIT
        sys
        .align 1
pinfo:  .words PROCINFO / 3
{PUTN}
"""


def looks(result) -> list[dict[str, int]]:
    n = said(result)
    assert len(n) == 5 * len(WORDS), result.console
    k = len(WORDS)
    return [dict(zip(WORDS, n[i : i + k], strict=True)) for i in range(0, len(n), k)]


def test_every_tick_of_a_process_is_in_one_state():
    first, call1, call2, idle1, idle2 = looks(run(INIT, CHILD))
    # Between any two looks the states together gained exactly the clock's
    # ticks: none is lost or counted twice.
    for a, b in [(first, call1), (call1, call2), (call2, idle1), (idle1, idle2)]:
        gained = sum(b[w] - a[w] for w in STATES)
        assert gained == b["TIME"] - a["TIME"], (a, b)
        # ... and none went back: a stretch counted twice for a while, then
        # once, would (the timer cuts a spin short, so not by much).
        assert all(b[w] >= a[w] for w in STATES), (a, b)
    # While it waits for its call, only PI_CALL grows, by every tick;
    # while it waits in receive, only PI_IDLE does.
    assert call1["STATE"] == call2["STATE"] == L["ST_CALL"], (call1, call2)
    assert idle1["STATE"] == idle2["STATE"] == L["ST_RECEIVE"], (idle1, idle2)
    for a, b, word in [(call1, call2, "CALL"), (idle1, idle2, "IDLE")]:
        assert b["TIME"] - a["TIME"] >= NAP, (a, b)  # the look straddled the nap
        for w in STATES:
            want = b["TIME"] - a["TIME"] if w == word else 0
            assert b[w] - a[w] == want, (w, a, b)
    # No look counts more of user mode than of running.
    assert all(n["SYS"] >= 0 for n in (first, call1, call2, idle1, idle2))
    # Its spins were in user mode, its sleep in no other state but OTHER.
    assert call1["CPU"] >= 4 * SPIN, call1
    # It reads the clock before it calls sleep: the call's way into the
    # kernel (hundreds of ticks, taking the lock on 3 harts) is SYS's. A
    # sleeper wakes at a pick, which may come a little after its time.
    assert SLEEP - 2_000 <= call1["OTHER"] <= SLEEP + 2_000, call1
    assert call1["IDLE"] == call1["FUTEX"] == 0, call1


def test_a_look_at_a_process_just_started_counts_from_its_start():
    first = looks(run(INIT, CHILD))[0]
    assert first["STATE"] in (L["ST_READY"], L["ST_RUNNING"]), first
    assert all(first[w] >= 0 for w in STATES), first
    assert 0 < sum(first[w] for w in STATES) < 1_000_000, first


def test_every_change_of_state_goes_through_enter():
    # Proc::enter counts the ticks of the state a slot leaves: a store of
    # PCB_STATE anywhere else would put a stretch in the wrong word, which
    # the sums above may not see. Neither the Rust nor the assembly stores
    # one.
    kernel = ROOT / "tryst" / "kernel"
    stores = [
        (path.name, n)
        for path in sorted(kernel.glob("*.tst"))
        for n, line in enumerate(path.read_text().splitlines(), 1)
        if re.search(r"\bset\([\w:]*PCB_STATE\b", line)
    ]
    assert [name for name, _ in stores] == ["proc.tst"], stores
    # Nor a raw store by address: outside proc.tst the word is not named
    # but to import it (Proc::state reads it).
    named = [
        (path.name, n)
        for path in sorted(kernel.glob("*.tst"))
        if path.name != "proc.tst"
        for n, line in enumerate(path.read_text().splitlines(), 1)
        if "PCB_STATE" in line and not line.startswith("use layout::PCB_STATE;")
    ]
    assert named == [], named
    rust = sorted((ROOT / "kernel" / "rust" / "trykern" / "src").glob("*.rs"))
    built = {"kernel-tryst.s", "trykern.s"}  # from the Tryst and the Rust
    hand = [p for p in (ROOT / "kernel").glob("*.s") if p.name not in built]
    others = [
        (path.name, n)
        for path in [*rust, *hand]
        for n, line in enumerate(path.read_text().splitlines(), 1)
        if re.search(r"\bset\([\w:]*PCB_STATE\b|\b(sw|st)\b.*PCB_STATE\(", line)
    ]
    # Not an empty glob: the Rust shrinks as it becomes Tryst, but while
    # its directory is there the glob must find what is in it.
    assert len(hand) > 5, hand
    assert rust or not (ROOT / "kernel" / "rust").exists(), rust
    assert others == [], others


def lock_free(path: str, start: str, end: str = "call  klock_take") -> str:
    """The lines of kernel/`path` from `start` to the first `end`, the
    lock it takes first."""
    text = (ROOT / "kernel" / path).read_text()
    begin = text.index(start)
    return text[begin : text.index(end, begin)]


def test_what_runs_without_the_lock_writes_only_when_it_stopped():
    # proc and hartinfo read the counts a hart keeps in its window, between
    # two looks at its sequence count (design 5.5), so a count kept there
    # never goes back between two readings. What a hart does outside a
    # window (ktrap's prologue, idle after its wfi) only
    # leaves the time it stopped in one word, which a reader takes as the
    # end of the stretch; a count written there would let a reading land
    # between its words and fall by a whole stretch (the review of d029d13).
    trap = lock_free("trap.s", "ktrap:")
    woke = lock_free("sched.s", "        wfi", "call  ltake")  # SCHED, since C2
    assert "hart_left" in trap, trap
    assert "hart_woke" not in woke and "0(t6)" in woke, woke  # t6: hart_woke
    counted = (
        r"\b(PCB_CPU|PCB_RAN|hart_ran|hart_user|hart_idle|hart_waits"
        r"|hart_seen|hart_dozed)\b"
    )
    assert not re.search(counted, trap + woke), (trap, woke)


# Init and two children each make system calls without a stop for SPIN
# rounds, then init reads each hart's counts: user, idle and lock waits,
# and the ticks since the hart started.
HARTS_BUSY = f"""
        .gp   USER_GP
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        li    a0, SYS_SPAWN
        li    a1, 2
        sys
        li    s1, {SPIN // 10}
1:      li    a0, SYS_FDFLAGS          # E_BADF at once, under K (C4c)
        li    a1, -1
        sys
        addi  s1, s1, -1
        bnez  s1, 1b
        li    s2, 0                    # harts 0, 1, -1: the middle nine
2:      li    a0, SYS_HARTINFO         # count from 0 outwards
        mv    a1, s2
        la    a2, hinfo
        sys
        bnez  a0, 3f                   # E_NOHART: no more
        lw    a0, hinfo + HI_USER
        call  putn
        lw    a0, hinfo + HI_IDLE
        call  putn
        lw    a0, hinfo + HI_LOCK
        call  putn
        lw    a0, hinfo + HI_TIME
        lw    t0, hinfo + HI_STARTED
        sub   a0, a0, t0
        call  putn
        li    t0, 1                    # the next: 0, 1, -1, then stop
        beq   s2, t0, 4f
        li    t0, -1
        beq   s2, t0, 3f
        li    s2, 1
        j     2b
4:      li    s2, -1
        j     2b
3:      li    a1, 0
        li    a0, SYS_EXIT
        sys
        .align 1
hinfo:  .words HARTINFO / 3
{PUTN}
"""

CALLS_FOREVER = """
        .gp   USER_GP
1:      li    a0, SYS_FDFLAGS          # E_BADF at once, under K (C4c)
        li    a1, -1
        sys
        j     1b
"""


# The same, with nobody calling: init only counts down, its children spin.
# Harts still meet at the lock now and then (at boot, on timer ticks).
HARTS_QUIET = HARTS_BUSY.replace(
    "1:      li    a0, SYS_FDFLAGS          # E_BADF at once, under K (C4c)\n"
    "        li    a1, -1\n        sys\n        addi  s1, s1, -1",
    "1:      addi  s1, s1, -1",
)
assert HARTS_QUIET != HARTS_BUSY
SPINS_FOREVER = "1:      j     1b"
YIELDS_FOREVER = """
        .gp   USER_GP
1:      li    a0, SYS_YIELD
        sys
        j     1b
"""


def harts_counts(init: str, child: str, harts: int) -> list[tuple[int, ...]]:
    """(user, idle, lock, ticks run) of harts 0, 1 and -1, those present."""
    result = run(init, child, child, harts=harts)
    n = said(result)
    got = [tuple(n[i : i + 4]) for i in range(0, len(n), 4)]
    assert len(got) == harts, result.console
    return got


def test_harts_wait_for_the_kernel_lock_when_they_call_at_once(harts):
    busy = harts_counts(HARTS_BUSY, CALLS_FOREVER, harts)
    quiet = harts_counts(HARTS_QUIET, SPINS_FOREVER, harts)
    waited = [sum(lock for _, _, lock, _ in got) for got in (busy, quiet)]
    if harts == 1:
        assert waited == [0, 0], (busy, quiet)  # a hart alone never waits
    else:
        # Three callers on three harts: each call takes the lock, so they
        # wait for it far more than harts that seldom enter the kernel.
        assert waited[0] > 10 * waited[1], (busy, quiet)
    # What each hart counts never comes to more than it ran.
    for user, idle, lock, ran in busy + quiet:
        assert min(user, idle, lock) >= 0 and user + idle + lock <= ran, busy


# Init lets a spinning child get going, then reads each hart twice in a
# row and prints the ticks between the two readings and the HI_USER they
# gained. A hart that runs the child counts the stretch it is in.
SPIN_TWICE = f"""
        .gp   USER_GP
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        {nap(20_000)}
        li    s2, 0                    # harts 0, 1, -1
1:      li    a0, SYS_HARTINFO
        mv    a1, s2
        la    a2, hinfo
        sys
        lw    s3, hinfo + HI_TIME
        lw    s4, hinfo + HI_USER
        li    a0, SYS_HARTINFO
        mv    a1, s2
        la    a2, hinfo
        sys
        lw    a0, hinfo + HI_TIME
        sub   a0, a0, s3
        call  putn
        lw    a0, hinfo + HI_USER
        sub   a0, a0, s4
        call  putn
        li    t0, -1
        beq   s2, t0, 2f
        sub   s2, zero, s2             # 0, then 1 and -1
        bnez  s2, 1b
        li    s2, 1
        j     1b
2:      li    a1, 0
        li    a0, SYS_EXIT
        sys
        .align 1
hinfo:  .words HARTINFO / 3
{PUTN}
"""


@pytest.mark.parametrize("harts", [3], indirect=True)
def test_a_hart_running_a_process_counts_the_stretch_it_is_in(harts):
    n = said(run(SPIN_TWICE, SPINS_FOREVER, harts=harts))
    pairs = list(zip(n[0::2], n[1::2], strict=True))
    assert len(pairs) == harts, pairs
    # Two readings apart by a call: far less than a quantum, so the
    # spinner's hart traps rarely between them. It counted nearly all.
    assert all(gap > 0 for gap, _ in pairs), pairs
    assert max(user / gap for gap, user in pairs) > 0.5, pairs


# A server whose client calls it without a pause traps into receive over
# and over, and often waits there for its client's record, which init's
# proc holds. A
# look in that wait must count its stretch of user mode up to the trap
# (its hart's hart_left), as the next look does once the stretch is counted: up to
# now, the next look would show less. Init looks at it LOOKS times and
# prints how many looks had PI_SYS negative, how many PI_CPU fell, the
# last PI_CPU, how many found it running, and the two process numbers.
LOOKS = 3000

LOOK_AT_SERVER = f"""
        .gp   USER_GP
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        li    a0, SYS_SPAWN            # and a client of it
        li    a1, 2
        sys
        mv    s6, a0
        li    s2, {LOOKS}
        li    s3, 0                    # the last PI_CPU
        li    s4, 0                    # readings with PI_SYS < 0
        li    s5, 0                    # readings where PI_CPU fell
        li    s7, 0                    # readings with it ST_RUNNING
1:      li    a0, SYS_PROC
        mv    a1, s1
        la    a2, pinfo
        sys
        lw    t0, pinfo + PI_SYS
        bgez  t0, 2f
        addi  s4, s4, 1
2:      lw    t0, pinfo + PI_CPU
        bge   t0, s3, 3f
        addi  s5, s5, 1
3:      mv    s3, t0
        lw    t0, pinfo + PI_STATE
        li    t1, ST_RUNNING
        bne   t0, t1, 4f
        addi  s7, s7, 1
4:      addi  s2, s2, -1
        bnez  s2, 1b
        mv    a0, s4
        call  putn
        mv    a0, s5
        call  putn
        mv    a0, s3
        call  putn
        mv    a0, s7
        call  putn
        mv    a0, s1
        call  putn
        mv    a0, s6
        call  putn
        li    a1, 0
        li    a0, SYS_EXIT
        sys
        .align 1
pinfo:  .words PROCINFO / 3
{PUTN}
"""

SERVER = """
        .gp   USER_GP
1:      li    a0, SYS_RECEIVE
        sys
        mv    a1, a0
        li    a0, SYS_REPLY
        li    a2, 0
        sys
        j     1b
"""

CLIENT = """
        .gp   USER_GP
        li    a0, SYS_GETPID
        sys
        addi  s1, a0, -1               # the server: spawned just before it
1:      li    a0, SYS_CALL
        mv    a1, s1
        li    a2, 0
        sys
        j     1b
"""


@pytest.mark.parametrize("harts", [3], indirect=True)
def test_a_look_while_a_process_waits_for_the_lock_never_goes_back(harts):
    result = run(
        LOOK_AT_SERVER, SERVER, CLIENT, harts=harts, files=True, max_steps=400_000_000
    )
    negative, fell, cpu, running, server, client = said(result)[:6]
    assert client == server + 1, result.console  # as CLIENT takes it
    # Looks that found it running (the client's call reached it) are the
    # looks that may meet its wait for the lock.
    assert cpu > 0 and running > LOOKS // 10, result.console
    assert (negative, fell) == (0, 0), result.console


def read_hart(word: str, hart: int, last: str, label: int) -> str:
    """HI_`word` of `hart` into t0; count a fall below `last` in s4."""
    return f"""
        li    a0, SYS_HARTINFO
        li    a1, {hart}
        la    a2, hinfo
        sys
        lw    t0, hinfo + HI_{word}
        bge   t0, {last}, {label}f
        addi  s4, s4, 1
{label}:  mv    {last}, t0"""


# The same meeting, seen by the harts: init reads each hart's HI_USER or
# HI_IDLE LOOKS times and prints how many readings fell below the one
# before, and the three last ones' sum. A hart woken from wfi waits for
# the lock as a trapped one does (hart_woke, hart_left).
def look_at_harts(word: str) -> str:
    return f"""
        .gp   USER_GP
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        li    a0, SYS_SPAWN
        li    a1, 2
        sys
        li    s2, {LOOKS}
        li    s4, 0
        li    s5, 0
        li    s6, 0
        li    s7, 0
1:      {read_hart(word, 0, "s5", 2)}
        {read_hart(word, 1, "s6", 3)}
        {read_hart(word, -1, "s7", 4)}
        addi  s2, s2, -1
        bnez  s2, 1b
        mv    a0, s4
        call  putn
        add   a0, s5, s6
        add   a0, a0, s7
        call  putn
        li    a1, 0
        li    a0, SYS_EXIT
        sys
        .align 1
hinfo:  .words HARTINFO / 3
{PUTN}
"""


@pytest.mark.parametrize("harts", [3], indirect=True)
@pytest.mark.parametrize("word", ["USER", "IDLE"])
def test_a_harts_times_never_go_back(harts, word):
    result = run(
        look_at_harts(word),
        SERVER,
        CLIENT,
        harts=harts,
        files=True,
        max_steps=400_000_000,
    )
    fell, total = said(result)[:2]
    assert total > 0, result.console
    assert fell == 0, result.console


# Past +H27 the clock's low word is negative, so a stretch's end left over
# from before it began (a hart's hart_left from before a long idle,
# or 0 from its start) would read as after it, unless resume sets it
# (the review of b4264d8).
WRAP_LOOKS = 300
FAR = 10_000_000  # more ticks than the whole run spends running anything
# Init sleeps until the clock is 3^27 - 3 x 10^12 ticks (high word 1, low
# word -3 x 10^12): every hart waits, so the machine skips there at once.
# Then it starts a spinner, on a hart whose hart_left is old, and
# looks at it and at one hart after another (0, 1, -1) LOOKS times. It
# prints how many looks had PI_SYS < 0, PI_CPU > FAR, HI_USER > FAR, and
# PI_CPU > 0 with the spinner ST_RUNNING (the looks the test is about:
# a stretch under way, seen from another hart).
WRAP = f"""
        .gp   USER_GP
        li    a1, -3000000000000
        li    a2, 1
        li    a0, SYS_SLEEP
        sys
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s1, a0
        li    s2, {WRAP_LOOKS}
        li    s3, 0                    # looks with PI_SYS < 0
        li    s4, 0                    # ... PI_CPU > FAR
        li    s5, 0                    # ... HI_USER > FAR
        li    s6, 0                    # ... running, PI_CPU > 0
        li    s7, 0                    # the hart: 0, 1, -1 in turn
        li    s8, {FAR}
1:      li    a0, SYS_PROC
        mv    a1, s1
        la    a2, pinfo
        sys
        lw    t0, pinfo + PI_SYS
        bgez  t0, 2f
        addi  s3, s3, 1
2:      lw    t0, pinfo + PI_CPU
        ble   t0, s8, 3f
        addi  s4, s4, 1
3:      lw    t1, pinfo + PI_STATE
        li    t2, ST_RUNNING
        bne   t1, t2, 6f
        blez  t0, 6f
        addi  s6, s6, 1
6:      li    a0, SYS_HARTINFO
        mv    a1, s7
        la    a2, hinfo
        sys
        lw    t0, hinfo + HI_USER
        ble   t0, s8, 4f
        addi  s5, s5, 1
4:      addi  s7, s7, 1                # 0, 1, then -1 for 2, then 0
        li    t0, 2
        bne   s7, t0, 5f
        li    s7, -1
5:      addi  s2, s2, -1
        bnez  s2, 1b
        mv    a0, s3
        call  putn
        mv    a0, s4
        call  putn
        mv    a0, s5
        call  putn
        mv    a0, s6
        call  putn
        lw    a0, hinfo + HI_TIMEH     # the clock was past the wrap: high
        call  putn                     # word 1, low word negative
        lw    t0, pinfo + PI_TIME
        li    a0, 1
        bltz  t0, 7f
        li    a0, 0
7:      call  putn
        li    a1, 0
        li    a0, SYS_EXIT
        sys
        .align 1
pinfo:  .words PROCINFO / 3
hinfo:  .words HARTINFO / 3
{PUTN}
"""


@pytest.mark.parametrize("harts", [3], indirect=True)
def test_a_stretch_begun_past_the_low_words_wrap_counts_from_its_start(harts):
    result = run(WRAP, SPINS_FOREVER, harts=harts, max_steps=60_000_000)
    negative, cpu_far, user_far, running, timeh, low_negative = said(result)[:6]
    assert (timeh, low_negative) == (1, 1), result.console  # the sleep worked
    assert running > 0, result.console  # it was seen mid-stretch
    assert (negative, cpu_far, user_far) == (0, 0, 0), result.console


# On a machine a look may hold the lock in the moment between a hart's
# clock read and its store of what it read, too short to meet here; a pause
# put there is how a test meets it. A look in it counts the stretch past
# the time then stored, and leaves where it counted to; a second pause,
# only then, lets another look come between the store and the lock take
# and find the earlier time there (the reviews of 015ac14 and 1252ee3: a
# look holds the lock past any fixed pause, and the hart then takes it).
# Nothing else changes, so a look that falls is the looks' doing.
PAUSE = "        li    t1, {n}\n9:      addi  t1, t1, -1\n        bnez  t1, 9b\n"
AGAIN = """        la    t1, {seen}
        add   t1, t1, {at}
        lw    t1, 0(t1)
        sub   t1, t1, {stored}
        blez  t1, 8f
        li    t1, 20000
9:      addi  t1, t1, -1
        bnez  t1, 9b
8:
"""
KTRAP = (
    "        csrr  t0, time                 # its stretch of user mode ends now:\n",
    "        la    t2, hart_left            # the one word written before the\n"
    "        add   t2, t2, t5               # lock (tests/test_proc_times.py)\n"
    "        sw    t0, 0(t2)\n",
    AGAIN.format(seen="hart_seen", at="t5", stored="t0"),
)
WOKE = (
    "        csrr  s2, time                 # it has work from now: taking SCHED\n",
    "        sw    s2, 0(t6)                # counts as waiting for it (HI_LOCK),\n",
    AGAIN.format(seen="hart_dozed", at="t5", stored="s2"),
)


def slowed(name: str, moment: tuple[str, str, str], n: int) -> str:
    """kernel/`name` paused `n` rounds after its clock read, and again after
    its store if a look has counted past it."""
    read, store, again = moment
    return str(
        kernel_with(name, read + store, read + PAUSE.format(n=n) + store + again)
    )


def slow_run(init: str, kernel: str, harts: int):
    image = build(init, SERVER, CLIENT, files=True, kernel=kernel)
    return run_image(image, harts=harts, max_steps=400_000_000)


@pytest.mark.parametrize("harts", [3], indirect=True)
def test_a_look_never_goes_back_when_ktrap_is_slow_to_store(harts):
    result = slow_run(LOOK_AT_SERVER, slowed("trap.s", KTRAP, 300), harts)
    negative, fell, _, running = said(result)[:4]
    assert running > LOOKS // 10, result.console  # it met the client's calls
    assert (negative, fell) == (0, 0), result.console


@pytest.mark.parametrize("harts", [3], indirect=True)
@pytest.mark.parametrize(
    ("word", "name", "moment", "n"),
    [("USER", "trap.s", KTRAP, 300), ("IDLE", "sched.s", WOKE, 3000)],
    ids=["USER", "IDLE"],
)
def test_a_harts_look_never_goes_back_when_its_store_is_slow(
    harts, word, name, moment, n
):
    result = slow_run(look_at_harts(word), slowed(name, moment, n), harts)
    fell, total = said(result)[:2]
    assert total > 0, result.console
    assert fell == 0, result.console


# A hart plugged in once the low word has wrapped negative: its idle starts
# where idle sets hart_dozed, not at the 0 left from boot, which would read
# as later than any negative time (the review of 1252ee3).
PLUGGED = 3**27 - 3_000_000_000_000  # ticks: high word 1, low -3 x 10^12
ROUNDS = 5
PLUGGED_IDLE = f"""
        .gp   USER_GP
        li    a1, -3000000000000
        li    a2, 1
        li    a0, SYS_SLEEP
        sys
        {nap(50_000)}
        li    s2, {ROUNDS}
1:      li    a0, SYS_HARTINFO
        li    a1, 1
        la    a2, hinfo
        sys
        call  putn
        lw    a0, hinfo + HI_IDLE
        call  putn
        lw    a0, hinfo + HI_TIME
        lw    t0, hinfo + HI_STARTED
        sub   a0, a0, t0
        call  putn
        {nap(10_000)}
        addi  s2, s2, -1
        bnez  s2, 1b
        li    a1, 0
        li    a0, SYS_EXIT
        sys
        .align 1
hinfo:  .words HARTINFO / 3
{PUTN}
"""


@pytest.mark.parametrize("harts", [1], indirect=True)
def test_a_hart_plugged_past_the_wrap_counts_idle_from_its_wait(harts):
    result = run(
        PLUGGED_IDLE, harts=harts, plug=[(PLUGGED + 10_000, 1)], max_steps=20_000_000
    )
    n = said(result)
    assert len(n) == 3 * ROUNDS, result.console
    rows = [n[i : i + 3] for i in range(0, len(n), 3)]
    assert all(err == 0 for err, _, _ in rows), rows  # hart 1 was there
    assert any(idle > 0 for _, idle, _ in rows), rows  # it was seen idle
    assert all(0 <= idle <= ran for _, idle, ran in rows), rows


def code(path: str, fn: str) -> str:
    """The body of `fn` in tryst/kernel/`path`, its comments left out."""
    text = (ROOT / "tryst" / "kernel" / path).read_text()
    begin = text.index(f"fn {fn}(")
    body = text[begin : text.index("\n}\n", begin)]
    return re.sub(r"//.*", "", body)


def test_a_look_takes_no_end_after_its_own_clock():
    # A hart's csrr after a look's clock and its store before the look's
    # load would give an end past HI_TIME or PI_TIME. That moment is a few
    # steps of the look's own, and no pause in kernel/*.s widens it, so
    # this is read from the source: each end is checked against the clock,
    # and both looks read the clock before they end a stretch.
    assert "now - left >= 0" in code("info.tst", "user_end")
    assert "now - woke >= 0" in code("info.tst", "idle_end")
    look = code("info.tst", "hartinfo")
    assert look.index("Time::now()") < look.index("user_end(") < look.index("idle_end(")
    times = code("procinfo.tst", "times")
    assert times.index("Time::now_low()") < times.index("user_end("), times


# Init and its two children call at once, as HARTS_BUSY's do; then init
# prints PI_LOCK and PI_SYS of itself and each child, and HI_LOCK of
# harts 0, 1 and -1, those present.
LOCKS_BUSY = f"""
        .gp   USER_GP
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        li    a0, SYS_SPAWN
        li    a1, 2
        sys
        li    s1, {SPIN // 10}
1:      li    a0, SYS_FDFLAGS          # E_BADF at once, under K (C4c)
        li    a1, -1
        sys
        addi  s1, s1, -1
        bnez  s1, 1b
        li    s1, 0                    # processes 0, 1 and 2
2:      li    a0, SYS_PROC
        mv    a1, s1
        la    a2, pinfo
        sys
        lw    a0, pinfo + PI_LOCK
        call  putn
        lw    a0, pinfo + PI_SYS
        call  putn
        addi  s1, s1, 1
        li    t0, 3
        bne   s1, t0, 2b
        li    s2, 0                    # harts 0, 1, -1
3:      li    a0, SYS_HARTINFO
        mv    a1, s2
        la    a2, hinfo
        sys
        bnez  a0, 5f                   # E_NOHART: no more
        lw    a0, hinfo + HI_LOCK
        call  putn
        li    t0, 1
        beq   s2, t0, 4f
        li    t0, -1
        beq   s2, t0, 5f
        li    s2, 1
        j     3b
4:      li    s2, -1
        j     3b
5:      li    a1, 0
        li    a0, SYS_EXIT
        sys
        .align 1
pinfo:  .words PROCINFO / 3
hinfo:  .words HARTINFO / 3
{PUTN}
"""


def test_each_process_counts_its_own_waits_for_the_lock(harts):
    result = run(LOCKS_BUSY, CALLS_FOREVER, CALLS_FOREVER, harts=harts)
    n = said(result)
    procs = [tuple(n[i : i + 2]) for i in range(0, 6, 2)]  # (lock, sys)
    harts_lock = n[6:]
    assert len(harts_lock) == harts, result.console
    # A wait for the lock is kernel time: part of PI_SYS, never more.
    for lock, sys_ in procs:
        assert 0 <= lock <= sys_, procs
    if harts == 1:
        assert all(lock == 0 for lock, _ in procs), procs  # nobody to wait for
    else:
        # Three callers on three harts each wait for the others' calls.
        assert all(lock > 0 for lock, _ in procs), procs
    # The processes' waits are some of the harts': a hart also waits for
    # the lock with no process (idle, a hart starting).
    assert sum(lock for lock, _ in procs) <= sum(harts_lock), (procs, harts_lock)


# Init looks at the second process it starts LOOKS times: it prints how
# many looks had PI_LOCK fall, how many had it above PI_SYS, and the last
# PI_LOCK.
LOOK_AT_LOCK = f"""
        .gp   USER_GP
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        li    a0, SYS_SPAWN            # the client
        li    a1, 2
        sys
        mv    s1, a0
        li    s2, {LOOKS}
        li    s3, 0                    # the last PI_LOCK
        li    s4, 0                    # looks where it fell
        li    s5, 0                    # looks with it above PI_SYS
1:      li    a0, SYS_PROC
        mv    a1, s1
        la    a2, pinfo
        sys
        lw    t0, pinfo + PI_LOCK
        bge   t0, s3, 2f
        addi  s4, s4, 1
2:      mv    s3, t0
        lw    t1, pinfo + PI_SYS
        bge   t1, t0, 3f
        addi  s5, s5, 1
3:      addi  s2, s2, -1
        bnez  s2, 1b
        mv    a0, s4
        call  putn
        mv    a0, s5
        call  putn
        mv    a0, s3
        call  putn
        li    a1, 0
        li    a0, SYS_EXIT
        sys
        .align 1
pinfo:  .words PROCINFO / 3
{PUTN}
"""


def test_the_callers_call_one_that_takes_k():
    # HARTS_BUSY, CALLS_FOREVER and LOCKS_BUSY make harts wait for K with
    # fdflags: a call that skipped it (free_calls) would wait for nothing.
    text = (ROOT / "kernel/data.s").read_text()
    words = []
    for line in text[text.index("free_calls:") :].splitlines():
        code = line.split("#")[0].removeprefix("free_calls:").strip()
        if code.startswith(".word"):
            words += code.removeprefix(".word").split(",")
        elif code:
            break  # the next label: the table has ended
    assert len(words) == L["SYS_CONOUT"] + 1, words  # read whole
    assert int(words[L["SYS_FDFLAGS"]]) == 0, "fdflags runs without K: pick another"


# Two callers that wait for K, on three harts: the one looked at waits in
# its own calls. A client of a server, whose own calls hardly wait: what
# its hart waited as it picked it (its record, which init's proc holds)
# went to its PI_LOCK until pick's kfold(0) (kernel/lock.s), past its
# PI_SYS 2,982 looks in 3,000 (MEASURED 2026-12-31, plain build). And a
# yielder, whose only waits are for its own record in yield's requeue
# before it leaves ST_RUNNING: without Proc::enter's kfold they went to
# the hart as it picked, and its PI_LOCK stayed 0 (the review of 43c13b10).
@pytest.mark.parametrize("harts", [3], indirect=True)
@pytest.mark.parametrize("pair", ["callers", "client", "yielder"])
def test_a_process_lock_waits_never_go_back_or_past_its_kernel_time(harts, pair):
    progs = {
        "callers": (CALLS_FOREVER, CALLS_FOREVER),
        "client": (SERVER, CLIENT),
        "yielder": (SPINS_FOREVER, YIELDS_FOREVER),
    }[pair]
    result = run(LOOK_AT_LOCK, *progs, harts=harts, files=True, max_steps=400_000_000)
    fell, above, last = said(result)[:3]
    if pair != "client":
        assert last > 0, result.console  # it did wait, so the looks saw waits end
    assert (fell, above) == (0, 0), result.console


# Init starts a server and a client of it, sleeps while they call and
# answer, and prints each hart's HI_LOCK, HI_IDLE and ticks run: only one
# of the two is ever ready, so one hart is enough for them.
PING_PONG = f"""
        .gp   USER_GP
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        li    a0, SYS_SPAWN            # the client
        li    a1, 2
        sys
        {nap(200_000)}
        li    s2, 0                    # harts 0, 1, -1
3:      li    a0, SYS_HARTINFO
        mv    a1, s2
        la    a2, hinfo
        sys
        bnez  a0, 5f                   # E_NOHART: no more
        lw    a0, hinfo + HI_LOCK
        call  putn
        lw    a0, hinfo + HI_IDLE
        call  putn
        lw    a0, hinfo + HI_TIME
        lw    t0, hinfo + HI_STARTED
        sub   a0, a0, t0
        call  putn
        li    t0, 1
        beq   s2, t0, 4f
        li    t0, -1
        beq   s2, t0, 5f
        li    s2, 1
        j     3b
4:      li    s2, -1
        j     3b
5:      li    a1, 0
        li    a0, SYS_EXIT
        sys
        .align 1
hinfo:  .words HARTINFO / 3
{PUTN}
"""


@pytest.mark.parametrize("harts", [3], indirect=True)
def test_a_call_wakes_no_other_hart(harts):
    result = run(PING_PONG, SERVER, CLIENT, harts=harts, files=True)
    n = said(result)
    got = [tuple(n[i : i + 3]) for i in range(0, len(n), 3)]  # (lock, idle, ran)
    assert len(got) == harts, result.console
    # Each call makes the server ready and blocks the client, so the
    # caller's hart runs the server and nobody is rung. An answer is
    # different: reply does not block, so the server goes back to user mode
    # with its client ready, a hart is rung for it, and the two meet at the
    # lock as the server calls receive (#234; a reply that waits for the
    # next call would end that too). Ringing on every ready, as before,
    # made the harts wait for the lock a quarter of the time; ringing as
    # the lock goes, under a fifth (measured 2026-12-26: 25% and 15%).
    lock = sum(lock for lock, _, _ in got)
    assert lock * 5 < sum(ran for *_, ran in got), got


# Init starts two children that spin, and spins too: each spawn's resume
# rings a hart for its child, so the three get a hart each. It prints each
# hart's HI_USER and ticks run.
THREE_SPIN = f"""
        .gp   USER_GP
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        li    a0, SYS_SPAWN
        li    a1, 2
        sys
        li    s1, {SPIN}
1:      addi  s1, s1, -1
        bnez  s1, 1b
        li    s2, 0                    # harts 0, 1, -1
3:      li    a0, SYS_HARTINFO
        mv    a1, s2
        la    a2, hinfo
        sys
        bnez  a0, 5f
        lw    a0, hinfo + HI_USER
        call  putn
        lw    a0, hinfo + HI_TIME
        lw    t0, hinfo + HI_STARTED
        sub   a0, a0, t0
        call  putn
        li    t0, 1
        beq   s2, t0, 4f
        li    t0, -1
        beq   s2, t0, 5f
        li    s2, 1
        j     3b
4:      li    s2, -1
        j     3b
5:      li    a1, 0
        li    a0, SYS_EXIT
        sys
        .align 1
hinfo:  .words HARTINFO / 3
{PUTN}
"""


@pytest.mark.parametrize("harts", [3], indirect=True)
def test_processes_started_one_by_one_get_a_hart_each(harts):
    result = run(THREE_SPIN, SPINS_FOREVER, SPINS_FOREVER, harts=harts)
    n = said(result)
    got = [tuple(n[i : i + 2]) for i in range(0, len(n), 2)]  # (user, ran)
    assert len(got) == harts, result.console
    # Every hart ran a process most of the time: none was left asleep.
    assert all(user * 2 > ran for user, ran in got), got
