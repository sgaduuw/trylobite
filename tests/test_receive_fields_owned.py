import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def test_every_field_receive_writes_is_one_checked_builds_hold_to_its_lock():
    # receive writes its own record under P[x] (design 3.3's notices and
    # server-side rows): each such word must be in proc.tst's p_owns, or
    # Proc::may_write lets a write to it pass in a checked build with no
    # lock held, and the lock assertion guards nothing for it. PCB_TURN,
    # receive's round robin over callers, is listed; its rotation over
    # notices must be too.
    ipc = (ROOT / "tryst/kernel/ipc.tst").read_text()
    proc = (ROOT / "tryst/kernel/proc.tst").read_text()
    owns = proc[proc.index("fn p_owns(") : proc.index("pub struct Proc")]
    bodies = []
    for name in ("receive", "take_notice", "take_kind", "flagged", "notice", "take"):
        m = re.search(r"\n(pub )?fn " + name + r"\(.*?\n}\n", ipc, re.S)
        assert m, name
        bodies.append(m.group(0))
    written = set(re.findall(r"\bp\.set\((PCB_[A-Z0-9_]+)", "".join(bodies)))
    # The parse worked:
    assert "PCB_TURN" in written and "PCB_PENDING" in written, written
    # p_owns covers these as ranges: PCB_A0 to PCB_A5, PCB_RANG to PCB_NOTES
    ranged = {"PCB_A0", "PCB_A1", "PCB_A2", "PCB_A3", "PCB_A4", "PCB_A5", "PCB_RANG"}
    missing = sorted(f for f in written - ranged if not re.search(rf"\b{f}\b", owns))
    assert missing == [], missing
