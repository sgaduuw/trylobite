"""fs_find (user/fs_find.s), the file server's search of a leaf: the
answer lib/rust/tryfs/src/node.rs's find gives, worked out here in
Python, for every key around each item's and from every place a walk
may start (find_from: the file server's leaf cursor), and from the
end and past it, which start from the first item. One program on the
bare machine asks every question and exits with the number of the first
it got wrong, or 0."""

import random
import re

from tests.kernel import detrytus
from tools import fs

L = fs.L
N_ITEMS, N_USED = L["N_ITEMS"], L["N_USED"]
IT_KLEN, IT_VLEN, IT_KEY = L["IT_KLEN"], L["IT_VLEN"], L["IT_KEY"]
KSLOT = 8  # words a question keeps for its key: longer than any here
Q_KEY = 5  # a question's words: start, strict, key length, the
Q_WORDS = Q_KEY + KSLOT  # position and exactness wanted, then the key


def cmp(a: list[int], b: list[int]) -> int:
    """key::cmp: word by word, then the shorter first."""
    for x, y in zip(a, b, strict=False):
        if x != y:
            return -1 if x < y else 1
    return (len(a) > len(b)) - (len(a) < len(b))


def leaf_words(items: list[tuple[list[int], int]]) -> tuple[list[int], list[int]]:
    """A leaf of items (key, words of value), in key order: its words up
    to where the items end, and each item's position."""
    words = [0] * N_ITEMS
    starts = []
    for key, vlen in items:
        starts.append(len(words))
        item = [0] * (IT_KEY + len(key) + vlen)
        item[IT_KLEN], item[IT_VLEN] = len(key), vlen
        item[IT_KEY : IT_KEY + len(key)] = key
        item[IT_KEY + len(key) :] = [7] * vlen
        words += item
    words[N_USED] = len(words) - N_ITEMS
    return words, starts


def find(items, starts, end, k, strict):
    """node::find: the first item whose key is k or more (more when
    strict), or the end, and whether its key is k."""
    for (key, _), pos in zip(items, starts, strict=True):
        c = cmp(key, k)
        if c > 0 or (c == 0 and not strict):
            return pos, int(c == 0)
    return end, 0


def keys_around(keys: list[list[int]]) -> list[list[int]]:
    out = [[], [-1], [10**9]]
    for k in keys:
        for d in (-1, 1):
            out.append([*k[:-1], k[-1] + d])
        out += [k, [*k, 0], k[:1]]
    return out


RANDOM = random.Random(3**11)


def some_items() -> list[tuple[list[int], int]]:
    """Keys as the tree has them: inodes, extents and entries of a few
    inodes, sharing first words, of lengths 2 to 6."""
    keys = set()
    for ino in (2, 3, 5, 6, 9):
        keys.add((ino, L["K_INODE"]))
        for end in RANDOM.sample(range(1, 40), 3):
            keys.add((ino, L["K_EXTENT"], end))
        for _ in range(2):
            name = RANDOM.sample(range(-9000, 9000), RANDOM.randint(1, 4))
            keys.add((ino, L["K_DIRENT"], *name))
    items = [(list(k), RANDOM.randint(0, 4)) for k in keys]
    # Python's tuple order is key::cmp's: word by word, the shorter first.
    items.sort(key=lambda i: tuple(i[0]))
    return items


def test_fs_find_answers_as_find_from_every_start() -> None:
    items = some_items()
    words, starts = leaf_words(items)
    end = len(words)
    questions = []
    for k in keys_around([key for key, _ in items]):
        for strict in (0, 1):
            want = find(items, starts, end, k, strict)
            for start in [N_ITEMS, *starts, end, end + 4]:
                questions.append((start, strict, k, want))
    data = []
    for start, strict, k, (pos, exact) in questions:
        data += [start, strict, len(k), pos, exact, *k, *[0] * (KSLOT - len(k))]

    def block(ws: list[int]) -> str:
        return "".join(
            "        .word " + ", ".join(map(str, ws[i : i + 8])) + "\n"
            for i in range(0, len(ws), 8)
        )

    program = f"""
        .include "include/layout.s"
        li    sp, {3 * 19_683}
        li    s0, questions
        li    s1, 0                    # s1: the question's number
        li    s2, {len(questions)}
1:      bge   s1, s2, 3f
        lw    t0, 0(s0)                # where the walk starts
        li    a4, found
        sw    t0, 0(a4)
        li    a0, leaf
        addi  a1, s0, {3 * Q_KEY}
        lw    a2, 6(s0)
        lw    a3, 3(s0)
        call  fs_find
        li    t0, found
        lw    t1, 0(t0)
        lw    t2, 9(s0)
        bne   t1, t2, 2f
        lw    t1, 3(t0)
        lw    t2, 12(s0)
        bne   t1, t2, 2f
        addi  s0, s0, {3 * Q_WORDS}
        addi  s1, s1, 1
        j     1b
2:      addi  a0, s1, 1                # wrong: its number, from 1
        j     4f
3:      li    a0, 0
4:      li    t0, POWER_PA
        sw    a0, 0(t0)
        .include "user/fs_find.s"
        .org  {4 * 19_683}             # RAM: the boot page is read-only
found:  .word 0, 0
leaf:
{block(words)}questions:
{block(data)}"""
    done = detrytus(
        "run",
        "--stats",
        "--ram-pages",
        "40",
        "--max-steps",
        "100000000",
        "-",
        stdin=program,
    )
    m = re.search(r"detrytus: \d+ steps, exit (-?\d+)", done.stderr)
    assert m, done.stderr
    wrong = int(m.group(1))
    assert wrong == 0, f"question {wrong - 1}: {questions[wrong - 1]}"
