"""Where a process's time goes: proc's PI_ time words (SYS_PROC) and
hartinfo's HI_LOCK (docs/kernel.md, Processes)."""

import re

from tests.kernel import ROOT, run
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


# The child spins, sleeps, calls init, and once init has answered waits
# in receive for ever; init looks at it twice in its call and twice in
# its receive, and once just after it starts.
CHILD = f"""
        .gp   USER_GP
        li    s1, {SPIN}
1:      addi  s1, s1, -1
        bnez  s1, 1b
        {nap(SLEEP)}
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
    # While it waits for its call, only PI_CALL grows, by every tick;
    # while it waits in receive, only PI_IDLE does.
    assert call1["STATE"] == call2["STATE"] == L["ST_CALL"], (call1, call2)
    assert idle1["STATE"] == idle2["STATE"] == L["ST_RECEIVE"], (idle1, idle2)
    for a, b, word in [(call1, call2, "CALL"), (idle1, idle2, "IDLE")]:
        assert b["TIME"] - a["TIME"] >= NAP, (a, b)  # the look straddled the nap
        for w in STATES:
            want = b["TIME"] - a["TIME"] if w == word else 0
            assert b[w] - a[w] == want, (w, a, b)
    # Its spin was in user mode, its sleep in no other state but OTHER.
    assert call1["CPU"] >= 2 * SPIN, call1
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
    rust = sorted((ROOT / "kernel" / "rust" / "trykern" / "src").glob("*.rs"))
    built = {"kernel-tryst.s", "trykern.s"}  # from the Tryst and the Rust
    hand = [p for p in (ROOT / "kernel").glob("*.s") if p.name not in built]
    others = [
        (path.name, n)
        for path in [*rust, *hand]
        for n, line in enumerate(path.read_text().splitlines(), 1)
        if re.search(r"\bset\([\w:]*PCB_STATE\b|\b(sw|st)\b.*PCB_STATE\(", line)
    ]
    assert len(rust) > 5 and len(hand) > 5, (rust, hand)  # not an empty glob
    assert others == [], others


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
1:      li    a0, SYS_GETPID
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
1:      li    a0, SYS_GETPID
        sys
        j     1b
"""


def harts_busy(harts: int) -> list[tuple[int, int, int, int]]:
    """(user, idle, lock, ticks run) of harts 0, 1 and -1, those present."""
    result = run(HARTS_BUSY, CALLS_FOREVER, CALLS_FOREVER, harts=harts)
    n = said(result)
    got = [tuple(n[i : i + 4]) for i in range(0, len(n), 4)]
    assert len(got) == harts, result.console
    return got


def test_a_hart_alone_never_waits_for_the_kernel_lock():
    [(user, idle, lock, ran)] = harts_busy(1)
    assert lock == 0, (user, idle, lock, ran)


def test_harts_that_call_at_once_wait_for_the_lock_and_say_so():
    got = harts_busy(3)
    # Three callers on three harts: each call takes the lock, so some take
    # finds it held. What each hart counts never comes to more than it ran.
    assert sum(lock for _, _, lock, _ in got) > 0, got
    for user, idle, lock, ran in got:
        assert min(user, idle, lock) >= 0 and user + idle + lock <= ran, got
