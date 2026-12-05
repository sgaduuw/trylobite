"""ipd's ip_tcopy and ip_tshift (user/ipd.s), taken from its source and
run on their own: four octets at a time with bld and bst, then one at a
time, from and to any tryte, and down over themselves, with nothing
outside the copy touched."""

import random
import re

from tests.kernel import ROOT, detrytus

BASE = 19_683 * 2  # page 2's centre: the octets, guards around each case
GUARD = 5
LENGTHS = [*range(0, 21), 31, 32, 33, 47, 1460]


def routines() -> str:
    """ip_tshift and ip_tcopy, as user/ipd.s has them."""
    text = (ROOT / "user" / "ipd.s").read_text()
    m = re.search(r"^ip_tshift:.*?^5:      ret\n", text, re.S | re.M)
    assert m, "ip_tcopy not found in user/ipd.s"
    return m.group(0)


def cases() -> tuple[list[tuple[str, int, int, int]], int]:
    """(routine, a0, a1, a2) in order, over one buffer at BASE: copies
    between separate spans at every residue mod 3, then shifts down over
    themselves by 1 to 5. Addresses are offsets from BASE."""
    out, at = [], GUARD
    for n in LENGTHS:
        for s in range(3):
            for d in range(3):
                src = at + s
                dst = src + n + GUARD + d
                out.append(("ip_tcopy", src, dst, n))
                at = dst + n + GUARD + 3 - (dst + n + GUARD) % 3
    for n in LENGTHS:
        for drop in range(1, 6):
            if drop > n:
                continue
            out.append(("ip_tshift", at, n, drop))  # buffer at, n held, drop
            at += n + GUARD + 3 - (n + GUARD) % 3
    return out, at + GUARD


def expected(octets: list[int], todo) -> list[int]:
    m = list(octets)
    for fn, a0, a1, a2 in todo:
        if fn == "ip_tshift":  # buffer a0 of a1 trytes, drop the first a2
            a0, a1, a2 = a0 + a2, a0, a1 - a2
        for i in range(a2):  # first to last, as the routine promises
            m[a1 + i] = m[a0 + i]
    return m


def program(octets: list[int], want: list[int], todo) -> str:
    calls = []
    for fn, a0, a1, a2 in todo:
        if fn == "ip_tshift":
            calls.append(f"li a0, {BASE + a0}\n li a1, {a1}\n li a2, {a2}\n call {fn}")
        else:
            calls.append(
                f"li a0, {BASE + a0}\n li a1, {BASE + a1}\n li a2, {a2}\n call {fn}"
            )
    n = len(octets)
    data = ",".join(map(str, octets))
    good = ",".join(map(str, want))
    return f"""
        .include "include/layout.s"
{chr(10).join(calls)}
        li    t0, {BASE}               # count the trytes that differ
        li    t1, want
        li    t2, {n}
        li    a0, 0
1:      beqz  t2, 3f
        lt    t3, 0(t0)
        lt    t4, 0(t1)
        beq   t3, t4, 2f
        addi  a0, a0, 1
2:      addi  t0, t0, 1
        addi  t1, t1, 1
        addi  t2, t2, -1
        j     1b
3:      li    t0, POWER_PA
        sw    a0, 0(t0)
{routines()}
        .org  {BASE}                   # the word centred there starts a tryte
        .tryte 0                       # below it: the octets start at BASE
        .tryte {data}
want:   .tryte {good}
"""


def test_ip_tcopy_moves_octets_at_any_alignment_and_down_over_itself() -> None:
    todo, size = cases()
    rng = random.Random(97)
    octets = [rng.randrange(256) for _ in range(size)]
    want = expected(octets, todo)
    assert want != octets
    done = detrytus(
        "run", "--stats", "--ram-pages", "16", "-", stdin=program(octets, want, todo)
    )
    m = re.search(r"detrytus: \d+ steps, exit (-?\d+)", done.stderr)
    assert m, done.stderr
    assert int(m.group(1)) == 0, f"{m.group(1)} trytes wrong"
