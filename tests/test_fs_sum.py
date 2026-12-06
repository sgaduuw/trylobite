"""fs_sum (servers/fsd/fs_sum.s), the file server's sum of a node, the superblock
and every data block: the same sum as crates/tryfs/src/sum.rs, or no
mount succeeds and no read is believed. A program here calls it on words
of its own and exits with the sum, which is checked against sum.rs's
rule worked out in Python."""

import random
import re

import pytest

from tests.kernel import EXIT, detrytus, run

WORD_MAX = (3**27 - 1) // 2  # sum.rs's WORD_MAX
WRAP = 3**27


def step(s: int, w: int) -> int:
    """sum::step: s = 2s + w, brought back within a word."""
    t = s + s + w
    if t > WORD_MAX:
        t -= WRAP
    elif t < -WORD_MAX:
        t += WRAP
    return t


def expected(words: list[int], skip: int) -> int:
    s = 0
    for i, w in enumerate(words):
        s = step(s, 0 if i == skip else w)
    return s


def fs_sum(words: list[int], skip: int) -> int:
    """What fs_sum leaves at out for words and skip, run on the machine."""
    data = "".join(f"        .word {w}\n" for w in words)
    init = f"""
        la    a0, sum_words
        li    a1, {len(words)}
        li    a2, {skip}
        la    a3, sum_out
        call  fs_sum
        la    t0, sum_out
        lw    a1, 0(t0)
        {EXIT}
        .include "servers/fsd/fs_sum.s"
sum_out: .word 777                     # not a sum of any case: fs_sum must write it
sum_words:
{data}        .word 1234567                # past the end: never summed
"""
    return run(init).code_of(0)


RANDOM = random.Random(3**9)
WORDS = [RANDOM.randint(-WORD_MAX, WORD_MAX) for _ in range(500)]
N = len(WORDS)


@pytest.mark.parametrize(
    ("words", "skip"),
    [
        (WORDS, 0),
        (WORDS, N - 1),
        (WORDS, N // 2),
        (WORDS, N),  # past the end, as a data block's: every word counts
        (WORDS[:10], 20),  # further past it: still every word, and no more
        ([], 0),
        ([WORD_MAX] * 60, 60),  # wraps upward at every step
        ([-WORD_MAX] * 60, 60),  # and downward
        ([WORD_MAX, -WORD_MAX] * 30 + [WORD_MAX], 3),
    ],
    ids=[
        "skip-first",
        "skip-last",
        "skip-middle",
        "skip-past-end",
        "skip-far-past-end",
        "no-words",
        "all-max",
        "all-min",
        "alternating-extremes",
    ],
)
def test_fs_sum_is_sum_rs_sum(words: list[int], skip: int) -> None:
    want = expected(words, skip)
    assert fs_sum(words, skip) == want, f"{len(words)} words, skip {skip}"


def test_the_skipped_word_counts_as_zero_wherever_it_is() -> None:
    # The precondition every case above rests on: skipping a word changes
    # the sum, so a routine that ignored skip would be caught.
    assert expected(WORDS, 0) != expected(WORDS, N)
    assert expected(WORDS, N - 1) != expected(WORDS, N)


def bare_fs_sum(words: list[int], skip: int) -> int:
    """fs_sum on the bare machine, for more words than a test program
    under the kernel may hold (one page): the sum is the exit code."""
    data = "".join(
        "        .word " + ", ".join(map(str, words[i : i + 8])) + "\n"
        for i in range(0, len(words), 8)
    )
    program = f"""
        .include "include/layout.s"
        li    a0, sum_words
        li    a1, {len(words)}
        li    a2, {skip}
        li    a3, sum_out
        call  fs_sum
        li    t0, sum_out
        lw    a0, 0(t0)
        li    t0, POWER_PA
        sw    a0, 0(t0)
        .include "servers/fsd/fs_sum.s"
        .org  {2 * 19_683}             # RAM: the boot page is read-only
sum_out: .word 777
sum_words:
{data}        .word 1234567
"""
    done = detrytus("run", "--stats", "--ram-pages", "16", "-", stdin=program)
    m = re.search(r"detrytus: \d+ steps, exit (-?\d+)", done.stderr)
    assert m, done.stderr
    return int(m.group(1))


# More than a page of words (6,561): the file server sums a data block of
# a page, and wsum stops within a page a step and starts again where it
# was, so here the stops fall inside the words.
LONG = random.Random(3**10).choices(range(-WORD_MAX, WORD_MAX + 1), k=7_000)


@pytest.mark.parametrize("skip", [6_800, 100, 6_561, len(LONG)])
def test_fs_sum_over_more_than_a_page(skip: int) -> None:
    assert bare_fs_sum(LONG, skip) == expected(LONG, skip), skip
