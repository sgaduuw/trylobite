"""ipd's header fields (servers/ipd/ip_order.s), taken from their source and run
on their own: ip_ngetn reads and ip_nputn writes a number of 2, 3 or 4
octets, most significant first, at any tryte, as Frame::get_n and
Frame::put_n did a tryte at a time, with nothing outside the field
touched."""

import random
import re

from tests.kernel import ROOT, detrytus

BASE = 19_683 * 2  # page 2's centre: the octets
GUARD = 5
N = (2, 3, 4)


def routines() -> str:
    return (ROOT / "servers" / "ipd" / "ip_order.s").read_text()


def field(octets: list[int]) -> int:
    v = 0
    for o in octets:
        v = v << 8 | o
    return v


def run(octets: list[int], want: list[int], calls: list[str]) -> int:
    """Run calls over octets at BASE; the gets that differ (counted in s0
    by each call) plus the trytes that differ from want afterwards."""
    data = ",".join(map(str, octets))
    good = ",".join(map(str, want))
    program = f"""
        .include "include/layout.s"
        li    s0, 0
{chr(10).join(calls)}
        li    t0, {BASE}               # count the trytes that differ
        li    t1, want
        li    t2, {len(octets)}
1:      beqz  t2, 3f
        lt    t3, 0(t0)
        lt    t4, 0(t1)
        beq   t3, t4, 2f
        addi  s0, s0, 1
2:      addi  t0, t0, 1
        addi  t1, t1, 1
        addi  t2, t2, -1
        j     1b
3:      li    t0, POWER_PA
        sw    s0, 0(t0)
{routines()}
        .org  {BASE}
        .tryte 0
        .tryte {data}
want:   .tryte {good}
"""
    done = detrytus("run", "--stats", "--ram-pages", "16", "-", stdin=program)
    m = re.search(r"detrytus: \d+ steps, exit (-?\d+)", done.stderr)
    assert m, done.stderr
    return int(m.group(1))


def test_ip_ngetn_reads_2_to_4_octets_most_significant_first() -> None:
    rng = random.Random(791)
    octets = [rng.randrange(256) for _ in range(64)]
    calls = []
    for off in range(GUARD, GUARD + 9):  # every residue mod 3, three times
        for n in N:
            want = field(octets[off : off + n])
            calls.append(
                f"li a0, {BASE + off}\n li a1, {n}\n call ip_ngetn\n"
                f" li t0, {want}\n beq a0, t0, 1f\n addi s0, s0, 1\n1:"
            )
    assert run(octets, octets, calls) == 0


def test_ip_nputn_writes_the_low_octets_and_nothing_else() -> None:
    rng = random.Random(793)
    octets = [rng.randrange(256) for _ in range(200)]
    want = list(octets)
    calls, at = [], GUARD
    for n in N:
        for _ in range(6):
            # Any u32, held as its unsigned value: bits above the field's
            # are dropped, as Frame::put's `as u8` dropped them.
            v = rng.choice([0, 2**32 - 1, rng.randrange(2**32)])
            want[at : at + n] = [(v >> (8 * (n - 1 - i))) & 255 for i in range(n)]
            calls.append(
                f"li a0, {BASE + at}\n li a1, {v}\n li a2, {n}\n call ip_nputn"
            )
            at += n + 1 + (at % 3 == 0)  # a gap, and every residue mod 3
    assert at + GUARD < len(octets)
    assert want != octets
    assert run(octets, want, calls) == 0
