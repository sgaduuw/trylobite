"""trystd's typed writer (crates/trystd/src/io.rs, io/form.rs) on
detrytus: the guest program tests/rsay.rs writes every piece, format
value, old `Line` method and macro, and each line is held to what
Python's own formatting writes for the same value (#221, Review Focus 1
and 2), never to the guest's own output. Balanced ternary and Hept are
worked out here from their digit rules and the owner's alphabet."""

import math
import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image

RSAY = ROOT / "tests" / "rsay.rs"

WORD_MAX = (3**27 - 1) // 2
HEPT_DIGITS = "MNPQRSTUVWXYZ0123456789ABCD"

WORDS = [
    0,
    1,
    -1,
    13,
    -13,
    14,
    -14,
    9_841,
    -9_841,
    WORD_MAX,
    -WORD_MAX,
    1_234,
    -1_234,
    123_456_789_012,
    -987_654_321,
]
WIDTHS = [0, 2, 5, 13, 30]


def balanced(v: int, base: int) -> list[int]:
    """v's balanced digits in base (odd), most significant first."""
    half, out = base // 2, []
    while True:
        d = (v + half) % base - half
        out.append(d)
        v = (v - d) // base
        if v == 0:
            return out[::-1]


def tern(v: int) -> str:
    return "".join("-0+"[d + 1] for d in balanced(v, 3))


def hept(v: int) -> str:
    return "".join(HEPT_DIGITS[d + 13] for d in balanced(v, 27))


def millis(us: int) -> str:
    """Line::millis: milliseconds to the microsecond below 4,000 seconds,
    whole milliseconds from there on."""
    if us < 4_000 * 10**6:
        return f"{us // 1000}.{us % 1000:03}"
    return str(us // 1000)


def expected() -> list[str]:
    lines = []
    for v in WORDS:
        lines.append(f"dec {v} tern {tern(v)} hept {hept(v)}")
        for w in WIDTHS:
            lines.append(f"pad0 {w} {v:0{w}}")
            lines.append(f"right {w} [{v:>{w}}] [{v:<{w}}]")
        lines.append(f"nest [{f'{v:03}':>8}]")
    for b in [0, 8, 0o644, 0o100755, 0x80000000, 0xFFFFFFFF]:
        lines.append(f"b32 {b} {b:x} {b:o} {b:03o} {b:02x}")
    lines.append("str abc de fg h")
    lines.append("tryte -9841 9841")
    lines.append("trit -1 0 1")
    dword_max = (3**54 - 1) // 2
    for d in [
        0,
        -1,
        WORD_MAX + 1,
        -WORD_MAX - 1,
        math.factorial(25),
        dword_max,
        -dword_max,
    ]:
        lines.append(f"dword {d} [{d:>30}]")
    lines.append(f"rs [{'ab':>5}] [{'sshd':<16}]")
    for us in [0, 999, 12_345, 1_000_005]:
        lines.append(f"ms {millis(us)}")
    lines.append(f"ms {millis(3_999 * 10**6 + 999_999)}")
    lines.append(f"ms {millis(4_000 * 10**6 + 500_999)}")
    # A field cut off at the end of the line pads by the bytes of its piece
    # the line kept ("123" of 1234, three left), not by the whole piece.
    lines.append(f"edge [{f'{123:>5}'[:3]}]")
    for n in [0, -5, 2**32, WORD_MAX + 1, -WORD_MAX - 1, 2**63 - 1, -(2**63)]:
        # num_right's field stops at 24 columns.
        lines.append(f"num {n} [{n:>24}]")
    lines.append(f"left [{'ps':<6}]")
    lines.append(f"millis {millis(12_345)}")
    lines.append("error custom why 10.0.2.255")
    lines.append("piece custom why 4294967295 0")
    lines.append(f"line -42 {hept(-42)}")
    lines.append("say -42 more")
    lines.append("esay -42 err")
    lines.append("end")
    return lines


def test_hept_alphabet_matches_the_owners_examples():
    """The model itself, against ruling 2's examples."""
    cases = {13: "D", -13: "M", 14: "1M", -14: "ZD", 9_841: "DDD", 0: "0"}
    for v, want in cases.items():
        assert hept(v) == want
    assert hept(WORD_MAX) == "D" * 9 and hept(-WORD_MAX) == "M" * 9
    assert tern(WORD_MAX) == "+" * 27 and tern(14) == "+---"


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def test_say_matches_python_on_detrytus(shell):
    disk = bin_disk(programs=(RSAY,))
    result = run_image(shell, input="rsay\n", disk=disk, max_steps=200_000_000)
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    assert out.startswith("$ rsay\n") and out.endswith("$ \n"), out
    got = out[len("$ rsay\n") : -len("$ \n")].splitlines()
    assert got == expected()
