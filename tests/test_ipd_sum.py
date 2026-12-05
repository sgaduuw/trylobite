"""ipd's ip_sum (user/ipd.s), taken from its source and run on its own:
the Internet checksum, four octets at a time with bld, at every length
up to a page-sized frame, every alignment and starting sum, against
RFC 1071's sum a pair of octets at a time."""

import random
import re

from tests.kernel import ROOT, detrytus

BASE = 19_683 * 2  # page 2's centre: the octets
LENGTHS = [*range(0, 41), 63, 64, 65, 1460, 1514, 19_683]
STARTS = [0, 1, 65_535, 3 * 65_535 + 7]


def routine() -> str:
    """ip_sum, as user/ipd.s has it."""
    text = (ROOT / "user" / "ipd.s").read_text()
    m = re.search(r"^ip_sum:.*?^\s+ret\n", text, re.S | re.M)
    assert m, "ip_sum not found in user/ipd.s"
    return m.group(0)


def checksum(octets: list[int], start: int) -> int:
    """RFC 1071, a pair at a time, folded end-around."""
    s = start
    for i in range(0, len(octets) - 1, 2):
        s += octets[i] * 256 + octets[i + 1]
    if len(octets) % 2:
        s += octets[-1] * 256
    while s >= 65_536:
        s = s % 65_536 + s // 65_536
    return 65_535 - s


def run(octets: list[int], todo: list[tuple[int, int, int]]) -> int:
    """Run ip_sum for each (offset, length, start) over octets at BASE;
    the number of sums that differ from checksum()."""
    calls = []
    for off, n, start in todo:
        want = checksum(octets[off : off + n], start)
        calls.append(
            f"li a0, {BASE + off}\n li a1, {n}\n li a2, {start}\n call ip_sum\n"
            f" li t0, {want}\n beq a0, t0, 1f\n addi s0, s0, 1\n1:"
        )
    data = ",".join(map(str, octets))
    program = f"""
        .include "include/layout.s"
        li    s0, 0
{chr(10).join(calls)}
        li    t0, POWER_PA
        sw    s0, 0(t0)
{routine()}
        .org  {BASE}
        .tryte 0
        .tryte {data}
"""
    done = detrytus("run", "--stats", "--ram-pages", "16", "-", stdin=program)
    m = re.search(r"detrytus: \d+ steps, exit (-?\d+)", done.stderr)
    assert m, done.stderr
    return int(m.group(1))


def test_ip_sum_at_every_length_alignment_and_start() -> None:
    rng = random.Random(189)
    octets = [rng.randrange(256) for _ in range(19_683 + 8)]
    todo = [(off, n, start) for n in LENGTHS for off in range(3) for start in STARTS]
    assert run(octets, todo) == 0


def test_ip_sum_of_all_ones_and_all_zeros() -> None:
    # The sums at the edges of ones' complement: every 32-bit word
    # 2^32 - 1, which a fold must keep as 0xffff (a checksum of 0), not
    # 0; and nothing at all, a checksum of 0xffff.
    n = 19_683
    for fill in (255, 0):
        octets = [fill] * (n + 3)
        todo = [
            (off, k, s)
            for k in (0, 2, 4, 16, 17, 1460, n)
            for off in (0, 1)
            for s in (0, 65_535)
        ]
        assert run(octets, todo) == 0, fill
