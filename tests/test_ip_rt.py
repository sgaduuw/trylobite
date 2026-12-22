"""ip$memcpy, ip$memmove and ip$memset (servers/ipd/ip_rt.s), the IP
server's copies and fill: its Rust copies its records, and the headers
and replies it builds, with them, and clears its buffers with the fill,
so a tryte they get wrong is a packet or a record gone wrong. Each case
fills a region with distinct trytes of the whole range, runs the routine
on part of it and compares every tryte of the region with what a copy
through a temporary, or the fill, leaves as worked out here, guards
before and after included: dst gets exactly n trytes, nothing else
changes, and the routine returns dst.

The cases run on the bare machine, not under the kernel, so that they
can run at negative addresses too, where the kernel's data is and a
process never is: a program here makes its own page tables, maps its
data at positive or at negative virtual addresses, and runs the cases in
ring 0, translated as the IP server is. Pages left unmapped beside a
source show the reads keep to the words that hold its trytes: a word
never straddles a page (detrytus docs/isa.md 5.2), so a read of any word
past the source's ends at a page's edge is a page fault.

IP_RT names another routines file to run the cases on (a path from the
repository's root, or absolute), as for checking that they catch a
broken copy."""

import os
import random
import re
import warnings
import zlib
from dataclasses import dataclass

import pytest

from tests.kernel import detrytus
from tools.fs import PAGE

ROUTINES = os.environ.get("IP_RT", "servers/ipd/ip_rt.s")
if "IP_RT" in os.environ:
    # A stray IP_RT in the environment would make the file that ships go
    # untested with every test green: say so where a run's warnings show.
    warnings.warn(
        f"IP_RT is set: the tests run {ROUTINES}, not the shipped servers/ipd/ip_rt.s",
        stacklevel=1,
    )
HALF = PAGE // 2  # a page covers its centre and HALF trytes each side
TRYTE_MAX = 9841
G = 9  # guard trytes each side of every span: more than a read may pass
CODE_PAGE = 1  # the program, its page maps and nothing else
DATA_PAGE = 3  # the cases' records, regions and what each should become
ALIAS = 1000  # data page p is at virtual page p - ALIAS at a negative base
TRAPPED = 10**12  # exit codes from here on: a trap, its cause added

# The lengths of the prototype's exhaustive run
# (.superpowers/archive/copy-tools/micro/exhaust.sh): every length up to
# ten words and a bit, and the sizes the Rust file server copied most,
# when these cases were written for its copy (an Item's value is 120
# trytes, an Inode 128, a Key 184).
LENGTHS = [*range(32), 40, 59, 60, 61, 120, 128, 184]
MEMCPY, MEMMOVE, MEMSET = 0, 1, 2
NAMES = ["memcpy", "memmove", "memset"]


@dataclass
class Case:
    fn: int  # MEMCPY, MEMMOVE or MEMSET
    dst: int  # trytes from the region's first, as the region is laid out
    src: int  # the same, or for MEMSET the tryte it stores
    n: int
    region: list[int]  # what the region holds before the call

    def expected(self) -> list[int]:
        """The region after a copy through a temporary, what memmove
        must leave whatever the overlap and memcpy where there is none,
        or after n trytes of the fill's tryte."""
        after = self.region[:]
        if self.fn == MEMSET:
            after[self.dst : self.dst + self.n] = [self.src] * self.n
        else:
            after[self.dst : self.dst + self.n] = self.region[
                self.src : self.src + self.n
            ]
        return after

    def addresses(self, region: int) -> tuple[int, int]:
        """dst and src (memset's tryte as it is), the region at region."""
        if self.fn == MEMSET:
            return region + self.dst, self.src
        return region + self.dst, region + self.src

    def __str__(self) -> str:
        what = "tryte" if self.fn == MEMSET else "src +"
        return f"{NAMES[self.fn]} dst +{self.dst} {what}{self.src} n {self.n}"


def up3(k: int) -> int:
    return -(-k // 3) * 3


def trytes(seed: str, k: int) -> list[int]:
    """k distinct trytes from the whole range, the same for the same seed."""
    return random.Random(zlib.crc32(seed.encode())).sample(
        range(-TRYTE_MAX, TRYTE_MAX + 1), k
    )


def memcpy_case(d: int, s: int, n: int) -> Case:
    """dst d trytes and src s trytes past a word's first tryte, apart,
    each span with guards; the region starts at a word's first tryte."""
    dst = G + d
    src = up3(dst + n + G) + G + s
    size = up3(src + n + G)
    return Case(MEMCPY, dst, src, n, trytes(f"memcpy {d} {s} {n}", size))


def memmove_case(s: int, delta: int, n: int) -> Case:
    """src s trytes past a word's first tryte, dst delta trytes from it,
    in one buffer: they overlap for most lengths, both ways."""
    src, dst = G + s, G + s + delta
    size = up3(max(src, dst) + n + G)
    return Case(MEMMOVE, dst, src, n, trytes(f"memmove {s} {delta} {n}", size))


def memset_case(d: int, c: int, n: int) -> Case:
    """dst d trytes past a word's first tryte, with guards, filled with c:
    the region holds no other c, so a tryte stored past either end shows."""
    size = up3(G + d + n + G)
    region = [t for t in trytes(f"memset {d} {c} {n}", size + 1) if t != c]
    return Case(MEMSET, G + d, c, n, region[:size])


# The trytes the fill stores: zero, as a Rust buffer is cleared, either
# end of the range, and one of each sign within it.
FILLS = [0, 1, -1, 4321, -4321, TRYTE_MAX, -TRYTE_MAX]


def memcpy_cases(n: int) -> list[Case]:
    return [memcpy_case(d, s, n) for d in range(6) for s in range(6)]


def memmove_cases(n: int) -> list[Case]:
    return [memmove_case(s, delta, n) for s in range(6, 12) for delta in range(-6, 8)]


def memset_cases(n: int) -> list[Case]:
    return [memset_case(d, c, n) for d in range(3) for c in FILLS]


def words(t: list[int]) -> list[int]:
    """Trytes as words, three to a word, the first lowest (isa.md 5.2)."""
    t = t + [0] * (-len(t) % 3)
    return [t[i] + t[i + 1] * 3**9 + t[i + 2] * 3**18 for i in range(0, len(t), 3)]


def at(address: int, w: list[int]) -> str:
    """Words w, the first of them covering address, a word's first tryte."""
    assert (address + 1) % 3 == 0, address
    lines = [f"        .org  {address + 1}"]
    lines += [
        "        .word " + ", ".join(map(str, w[i : i + 8]))
        for i in range(0, len(w), 8)
    ]
    return "\n".join(lines) + "\n"


def first(page: int) -> int:
    """A page's first tryte, a word's first tryte."""
    return page * PAGE - HALF


# Ring +1 maps the pages the list at maps names and enters the runner in
# ring 0; a sys from there, or any trap, comes back here to power off.
# The runner calls the routine for each record at cases (fn, dst, src,
# n, region, expected, size: dst, src, region and expected are
# addresses, but memset's src is its tryte), counting its steps, and
# compares the region's size trytes with expected's. It ends with sys,
# a0 the steps of every call if every case was right, else
# -(failures * 10^6 + the first failing case + 1).
PROGRAM = """
        .include "include/layout.s"
        .equ  IP_I32_MASK, 4294967295  # 2^32 - 1, as servers/ipd/ipd.s has
                                       # it for ip_rt.s's memcmp
        .equ  FLAGS, PTE_LEAF + PTE_R + PTE_W + PTE_X + PTE_A + PTE_D
reset:
        li    t0, setup
        jalr  zero, 0(t0)
        .org  {code}
setup:
        la    t0, trap
        csrw  mtvec, t0
        li    t0, {root} * PAGE
        li    t1, PTE_PTR + {mid} * PAGE
        sw    t1, 0(t0)                # root entry 0: the mid table
        li    t0, {mid} * PAGE
        li    t1, PTE_PTR + {leaf} * PAGE
        sw    t1, 0(t0)                # mid entry 0: the leaf table
        la    t0, maps
        li    t5, {leaf} * PAGE
        li    t6, PAGE
1:      lw    t1, 0(t0)                # virtual page
        lw    t2, 3(t0)                # physical page, 0 at the end
        beqz  t2, 2f
        mul   t3, t2, t6
        addi  t3, t3, FLAGS
        li    t4, 3
        mul   t4, t4, t1
        add   t4, t4, t5
        sw    t3, 0(t4)
        addi  t0, t0, 6
        j     1b
2:      li    t0, {root} * PAGE + 1    # three-level paging from the root
        csrw  ptbr, t0
        la    t0, runner
        csrw  mtpc, t0
        li    t0, 0                    # PR = 0: tret enters ring 0
        csrw  mtstatus, t0
        tret
trap:
        csrr  t0, mtcause
        li    t1, CAUSE_SYSCALL
        beq   t0, t1, 1f
        li    a0, {trapped}
        add   a0, a0, t0
1:      li    t0, POWER_PA
        sw    a0, 0(t0)
runner:
        li    s0, {cases}
        li    s1, {ncases}
        li    s2, 0                    # failures
        li    s3, 0                    # the first failing case + 1
        li    s4, 0                    # this case
        li    s5, 0                    # the routine's steps
1:      beq   s4, s1, 8f
        lw    a0, 3(s0)
        lw    a1, 6(s0)
        lw    a2, 9(s0)
        mv    s6, a0
        lw    t0, 0(s0)
        csrr  s7, instret
        bnez  t0, 2f
        call  ip$memcpy
        j     3f
2:      addi  t0, t0, -1
        bnez  t0, 5f
        call  ip$memmove
        j     3f
5:      call  ip$memset
3:      csrr  t0, instret
        sub   t0, t0, s7
        add   s5, s5, t0
        bne   a0, s6, 6f               # it returns dst
        lw    t0, 12(s0)
        lw    t1, 15(s0)
        lw    t2, 18(s0)
4:      beqz  t2, 7f
        lt    t3, 0(t0)
        lt    t4, 0(t1)
        bne   t3, t4, 6f
        addi  t0, t0, 1
        addi  t1, t1, 1
        addi  t2, t2, -1
        j     4b
6:      addi  s2, s2, 1
        bnez  s3, 7f
        addi  s3, s4, 1
7:      addi  s0, s0, 21
        addi  s4, s4, 1
        j     1b
8:      mv    a0, s5
        beqz  s2, 9f
        li    t0, 1000000
        mul   a0, s2, t0
        add   a0, a0, s3
        sub   a0, zero, a0
9:      sys
        .compress
        .include "{routines}"
        .nocompress
maps:
{maps}        .word 0, 0
code_end: .word 0                       # a label binds to what follows it
        .assert code_end < {data_first}, "the program runs into its data"
"""


@dataclass
class Outcome:
    steps: int  # the routine's steps over every case
    failures: int
    first: int  # the first failing case, if any
    trap: int | None  # the cause, if the program trapped


def run_program(source: str, ram_pages: int) -> Outcome:
    done = detrytus(
        "run",
        "--stats",
        "--ram-pages",
        str(ram_pages),
        "--max-steps",
        "100000000",
        "-",
        stdin=source,
    )
    # The status is only the exit code's low byte, which can be anything:
    # the stats line has the whole code, and is there only if it ended.
    m = re.search(r"detrytus: \d+ steps, exit (-?\d+)", done.stderr)
    assert m, done.stderr
    code = int(m.group(1))
    if code >= TRAPPED:
        return Outcome(0, 0, 0, code - TRAPPED)
    if code < 0:
        failures, first = divmod(-code, 10**6)
        return Outcome(0, failures, first - 1, None)
    return Outcome(code, 0, 0, None)


class Layout:
    """Where a program's data goes: from physical page page on, mapped at
    virtual pages shift away, word-first trytes handed out in order."""

    def __init__(self, shift: int, page: int):
        self.shift = shift
        self.page = page
        self.next = first(page)
        self.blocks: list[str] = []

    def place(self, values: list[int]) -> int:
        """values placed at the next free word: the virtual address of
        the first of them."""
        address = self.next
        self.blocks.append(at(address, words(values)))
        self.next = address + up3(len(values))
        return address + self.shift * PAGE

    def last_page(self) -> int:
        return (self.next + HALF) // PAGE


def program(cases, shift: int, page: int = DATA_PAGE, more=()) -> tuple[str, int]:
    """The program running cases, its data from physical page page on,
    mapped shift pages away; more is (virtual page, physical page, its
    blocks) for pages of data the cases read from. With the RAM pages it
    needs."""
    data = Layout(shift, page)
    records = data.place([0] * 21 * len(cases))  # filled in below
    fields = []
    for c in cases:
        region = data.place(c.region)
        expected = data.place(c.expected())
        dst, src = c.addresses(region)
        fields += [c.fn, dst, src, c.n, region, expected, len(c.region)]
    data.blocks[0] = at(first(page), fields)
    last = data.last_page()
    pages = [(p, p) for p in (CODE_PAGE, CODE_PAGE + 1)]
    pages += [(p + shift, p) for p in range(page, last + 1)]
    pages += [(v, p) for v, p, _ in more]
    source = PROGRAM.format(
        code=first(CODE_PAGE) + 1,
        root=last + 1,
        mid=last + 2,
        leaf=last + 3,
        trapped=TRAPPED,
        cases=records + 1,  # the first record's first word
        ncases=len(cases),
        routines=ROUTINES,
        maps="".join(f"        .word {v}, {p}\n" for v, p in pages),
        data_first=first(DATA_PAGE),
    )
    blocks = [*data.blocks, *(b for _, _, bs in more for b in bs)]
    return source + "".join(blocks), last + 4


def check(cases, negative: bool) -> Outcome:
    source, ram_pages = program(cases, -ALIAS if negative else 0)
    return run_program(source, ram_pages)


@pytest.fixture
def harts() -> int:
    """Overrides tests/conftest.py's, which would run every test at 1 and
    3 harts: the bare machine has one whatever the count (the other harts
    would start stopped), so a second run would repeat the first, and as a
    skip it would show in every count of the suite's skips."""
    return 1


BASES = pytest.mark.parametrize("negative", [False, True], ids=["positive", "negative"])


@BASES
@pytest.mark.parametrize("n", LENGTHS)
def test_memcpy_copies_n_trytes_and_nothing_else(n: int, negative: bool) -> None:
    cases = memcpy_cases(n)
    out = check(cases, negative)
    assert out.trap is None, f"trapped, cause {out.trap}"
    assert out.failures == 0, f"{out.failures} wrong, first {cases[out.first]}"


@BASES
@pytest.mark.parametrize("n", LENGTHS)
def test_memmove_is_a_copy_through_a_temporary(n: int, negative: bool) -> None:
    cases = memmove_cases(n)
    out = check(cases, negative)
    assert out.trap is None, f"trapped, cause {out.trap}"
    assert out.failures == 0, f"{out.failures} wrong, first {cases[out.first]}"


@BASES
@pytest.mark.parametrize("n", LENGTHS)
def test_memset_stores_n_trytes_and_nothing_else(n: int, negative: bool) -> None:
    cases = memset_cases(n)
    assert all(c.src not in c.region for c in cases)  # a stray store shows
    out = check(cases, negative)
    assert out.trap is None, f"trapped, cause {out.trap}"
    assert out.failures == 0, f"{out.failures} wrong, first {cases[out.first]}"


# A source at either edge of a page whose neighbours are not mapped, at
# each of a word's three trytes: a read of a word holding none of its
# trytes would cross into an unmapped page and fault. Forward (memcpy)
# and backward (memmove to a dst above the source) each come to both
# edges first or last.
EDGE = 162  # trytes of source at each edge: the longest case, and a word more
EDGE_LENGTHS = [*range(9), 31, 32, 33, 128]


@dataclass
class EdgeCase:
    fn: int
    d: int  # dst's trytes past a word's first tryte
    n: int
    src: int  # where the source starts, a virtual address
    source: list[int]  # its n trytes
    region: list[int]  # dst's region before the call

    def expected(self) -> list[int]:
        after = self.region[:]
        after[G + self.d : G + self.d + self.n] = self.source
        return after

    def addresses(self, region: int) -> tuple[int, int]:
        return region + G + self.d, self.src

    def __str__(self) -> str:
        return f"{NAMES[self.fn]} dst +{self.d} src {self.src} n {self.n}"


def edge_cases(page: int) -> tuple[list[EdgeCase], list[str]]:
    """The cases for a source page at virtual page page, and its blocks
    (physical page DATA_PAGE): EDGE trytes at its bottom and its top."""
    low = trytes("edge low", EDGE)
    high = trytes("edge high", EDGE)
    bottom = page * PAGE - HALF  # its first tryte
    top_block = bottom + PAGE - EDGE  # where high starts
    cases = []
    for fn in (MEMCPY, MEMMOVE):
        for r in range(3):
            for d in range(3):
                for n in EDGE_LENGTHS:
                    seed = f"edge {fn} {r} {d} {n}"
                    region = trytes(seed, up3(G + d + n + G))
                    # From the bottom tryte r trytes into a word, and
                    # up to the top one r trytes short of a word's end.
                    src = bottom + r
                    cases.append(EdgeCase(fn, d, n, src, low[r : r + n], region))
                    end = EDGE - r
                    src = top_block + end - n
                    cases.append(EdgeCase(fn, d, n, src, high[end - n : end], region))
    blocks = [at(first(DATA_PAGE), words(low))]
    blocks.append(at(first(DATA_PAGE) + PAGE - EDGE, words(high)))
    return cases, blocks


@BASES
def test_reads_keep_to_the_words_that_hold_the_source(negative: bool) -> None:
    # The source page alone at its virtual page, the cases' pages above
    # it (so that memmove copies backward), a page unmapped between.
    shift = -ALIAS if negative else 200
    page = -ALIAS - 500 if negative else 100
    cases, blocks = edge_cases(page)
    source, ram_pages = program(
        cases, shift, DATA_PAGE + 1, [(page, DATA_PAGE, blocks)]
    )
    out = run_program(source, ram_pages)
    assert out.trap is None, f"trapped, cause {out.trap}: a read past the source"
    assert out.failures == 0, f"{out.failures} wrong, first {cases[out.first]}"


def steps(case: Case) -> int:
    source, ram_pages = program([case], 0)
    out = run_program(source, ram_pages)
    assert out.trap is None and out.failures == 0, out
    return out.steps


def test_misaligned_and_backward_copies_cost_about_what_aligned_ones_do() -> None:
    # Rust lays data out 8 trytes to a unit, so whether dst and src line
    # up alike on 3-tryte words is a coin toss that a frame's size or a
    # field's order flips: a copy at any alignment, and memmove's
    # backward copy, keep within half again of the aligned forward cost.
    aligned = steps(memcpy_case(0, 0, 128))
    for s in (2, 1):  # dst - src: 1, then 2, past a multiple of 3
        misaligned = steps(memcpy_case(0, s, 128))
        assert misaligned <= 1.5 * aligned, (s, misaligned, aligned)
    forward = steps(memcpy_case(0, 0, 1500))
    # dst 3 above (alike), then 4 above (not alike), src at 6: from the end.
    for case in (memmove_case(6, 3, 1500), memmove_case(6, 4, 1500)):
        backward = steps(case)
        assert backward <= 1.5 * forward, (backward, forward)
