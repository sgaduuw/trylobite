"""fs_find (servers/fsd/fs_find.s), the file server's search of a leaf: the
answer crates/tryfs/src/node.rs's find gives, worked out here in
Python, for every key around each item's and from every place a walk
may start (find_from: the file server's leaf cursor), and from the
end and past it, which start from the first item. One program on the
bare machine asks every question and exits with the number of the first
it got wrong, or 0.

And its slots (the array of each window's leaf, #201): the same
questions asked by them, then leaves that change one item at a time as
the file server changes them, the three calls (fs_slot_add, fs_slot_del,
fs_slot_resize) told first as node.rs tells the store, and the arrays
compared with the leaf's real item positions after each, and again after
the questions; a leaf changed without a call, as a split changes one
(room_at, tree.rs), which the search must see; a leaf of as many items as
a window's array holds and one of one more."""

import random
import re

from tests.kernel import detrytus
from tools import fs

L = fs.L
N_ITEMS, N_USED, N_COUNT = L["N_ITEMS"], L["N_USED"], L["N_COUNT"]
IT_KLEN, IT_VLEN, IT_KEY = L["IT_KLEN"], L["IT_VLEN"], L["IT_KEY"]
_ASM = (fs.ROOT / "servers" / "fsd" / "fs_find.s").read_text()
FS_SLOT_CAP = int(
    re.search(r"\.equ\s+FS_SLOT_CAP,\s*(\d+)", _ASM)[1]
)  # items an array holds
FS_SLOT_STRIDE = 3 + (FS_SLOT_CAP + 3) // 3  # words a window's slot record takes
SL_ARR, SL_NONE, SL_OFF = 9, -1, -2
NWIN = L["NWIN"]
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
    words[N_COUNT] = len(items)
    return words, starts


def find(items, starts, end, k, strict):
    """node::find: the first item whose key is k or more (more when
    strict), or the end, and whether its key is k."""
    for (key, _), pos in zip(items, starts, strict=True):
        c = cmp(key, k)
        if c > 0 or (c == 0 and not strict):
            return pos, int(c == 0)
    return end, 0


def block(ws: list[int]) -> str:
    """Words as .word lines."""
    return "".join(
        "        .word " + ", ".join(map(str, ws[i : i + 8])) + "\n"
        for i in range(0, len(ws), 8)
    )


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

    program = f"""
        .include "include/layout.s"
        li    sp, {3 * 19_683}
        li    s3, -1                   # s3: the window asked for: -1, walking, then 0
0:      li    s0, questions
        li    s1, 0                    # s1: the question's number
        li    s2, {len(questions)}
1:      bge   s1, s2, 3f
        lw    t0, 0(s0)                # where the walk starts
        li    a4, found
        sw    t0, 0(a4)
        li    t0, 1                    # the window's residency number
        sw    t0, 6(a4)
        li    a0, leaf
        addi  a1, s0, {3 * Q_KEY}
        lw    a2, 6(s0)
        lw    a3, 3(s0)
        mv    a5, s3
        call  fs_find
        beqz  a0, 6f
        li    a0, leaf                 # no array: made, and asked again
        mv    a1, s3
        li    a2, found
        call  fs_slot_verify
        j     1b
6:      li    t0, found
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
        bltz  s3, 4f
        li    t0, {len(questions)}     # by slots: after the walk's numbers
        add   a0, a0, t0
        j     4f
3:      bgez  s3, 5f
        li    s3, 0
        j     0b
5:      li    t0, fs_slots             # the slots must have been built
        lw    t1, 0(t0)
        li    t2, {len(items)}
        li    a0, {2 * len(questions) + 1}
        bne   t1, t2, 4f
        li    a0, 0
4:      li    t0, POWER_PA
        sw    a0, 0(t0)
        .include "servers/fsd/fs_find.s"
        .org  {4 * 19_683}             # RAM: the boot page is read-only
found:  .word 0, 0, 0
fs_slots: .words {9 * FS_SLOT_STRIDE}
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
    how = "walking"
    assert wrong != 2 * len(questions) + 1, (
        "no slots were built: a search by slots walked"
    )
    if wrong > len(questions):
        wrong, how = wrong - len(questions), "by slots"
    assert wrong == 0, f"{how}: question {wrong - 1}: {questions[wrong - 1]}"


# The program's subroutines, for the tests below: copy words, compare a
# window's record with a table, and ask a table of questions.
SUBS = f"""
# copy(dst, src, n): n words.
copy:   beqz  a2, 2f
1:      lw    t0, 0(a1)
        sw    t0, 0(a0)
        addi  a0, a0, 3
        addi  a1, a1, 3
        addi  a2, a2, -1
        bnez  a2, 1b
2:      ret

# check(table, k): 0 if window k's record is the table's: its n, and if n
# is not below 0, its used and its n entries.
check:  li    t0, {3 * FS_SLOT_STRIDE}
        mul   t0, t0, a1
        li    t1, fs_slots
        add   t0, t0, t1               # t0: the record
        lw    t1, 0(a0)
        lw    t2, 0(t0)
        bne   t1, t2, 9f
        bltz  t1, 8f
        lw    t2, 3(a0)
        lw    t3, 3(t0)
        bne   t2, t3, 9f
        addi  a0, a0, 6
        addi  t0, t0, {SL_ARR}
2:      beqz  t1, 8f
        lw    t2, 0(a0)
        lt    t3, 0(t0)
        bne   t2, t3, 9f
        addi  a0, a0, 3
        addi  t0, t0, 1
        addi  t1, t1, -1
        j     2b
8:      li    a0, 0
        ret
9:      li    a0, 1
        ret

# ask(table, count, leaf, k): 0, or the number, from 1, of the first
# question fs_find answered wrongly. A question: strict, the key's length,
# the position and exactness wanted, then the key.
ask:    addi  sp, sp, -21
        sw    ra, 0(sp)
        sw    s0, 3(sp)
        sw    s1, 6(sp)
        sw    s2, 9(sp)
        sw    s3, 12(sp)
        sw    s4, 15(sp)
        sw    s5, 18(sp)
        mv    s5, a4
        mv    s0, a0
        li    s1, 0
        mv    s2, a1
        mv    s4, a2
        mv    s3, a3
1:      bge   s1, s2, 3f
        li    a4, found
        li    t0, {N_ITEMS}
        sw    t0, 0(a4)
        sw    s5, 6(a4)
        mv    a0, s4
        addi  a1, s0, {3 * 4}
        lw    a2, 3(s0)
        lw    a3, 0(s0)
        mv    a5, s3
        call  fs_find
        beqz  a0, 5f
        mv    a0, s4                   # no array: made, and asked again
        mv    a1, s3
        li    a2, found
        call  fs_slot_verify
        j     1b
5:      li    t0, found
        lw    t1, 0(t0)
        lw    t2, 6(s0)
        bne   t1, t2, 2f
        lw    t1, 3(t0)
        lw    t2, 9(s0)
        bne   t1, t2, 2f
        addi  s0, s0, {3 * (4 + KSLOT)}
        addi  s1, s1, 1
        j     1b
2:      addi  a0, s1, 1
        j     4f
3:      li    a0, 0
4:      lw    ra, 0(sp)
        lw    s0, 3(sp)
        lw    s1, 6(sp)
        lw    s2, 9(sp)
        lw    s3, 12(sp)
        lw    s4, 15(sp)
        lw    s5, 18(sp)
        addi  sp, sp, 21
        ret
"""

ITEM = tuple[tuple[int, ...], int]  # key, words of value


def start_of(items: list[ITEM]) -> list[int]:
    return leaf_words(items)[1]


def question_rows(items: list[ITEM], keys: list[list[int]]) -> list[list[int]]:
    """Each key asked plain and strict: [strict, klen, pos, exact, key...]."""
    words, starts = leaf_words(items)
    rows = []
    for k in keys:
        for strict in (0, 1):
            pos, exact = find(items, starts, len(words), k, strict)
            rows.append([strict, len(k), pos, exact, *k, *[0] * (KSLOT - len(k))])
    return rows


def all_keys(items: list[ITEM], limit: int | None = None) -> list[list[int]]:
    """Every item's key and the keys around it, or `limit` of them: the
    first and last items' always."""
    keys = [list(k) for k, _ in items]
    if limit is not None and len(keys) > limit:
        keys = [keys[0], keys[-1], *RANDOM.sample(keys[1:-1], limit - 2)]
    return keys_around(keys)


def words_of(rows: list[list[int]]) -> list[int]:
    return [w for row in rows for w in row]


class Window:
    """What the slot record of a window must hold, as a leaf changes:
    `kind` is "valid" (the array is the leaf's item positions), "none" (no
    array yet) or "off" (too many items to slot)."""

    def __init__(self) -> None:
        self.kind = "none"
        self.id = 1  # the window's residency number: a new one when a leaf is put in

    def table(self, items: list[ITEM]) -> list[int]:
        words, starts = leaf_words(items)
        if self.kind == "none":
            return [SL_NONE]
        if self.kind == "off":
            return [SL_OFF]
        return [len(starts), words[N_USED], *starts]

    def searched(self, items: list[ITEM]) -> None:
        """A search made by slots: builds the array, if there is none, or
        it is not the leaf's (a split changed the leaf)."""
        if self.kind != "off":
            self.kind = "valid" if len(items) <= FS_SLOT_CAP else "off"


WINS = (0, NWIN - 1)  # the windows the steps use: the first and the last


def run_steps(steps: list[dict]) -> None:
    """Run steps on the bare machine, each one: window `win`'s leaf
    becomes `items`; the hook, if any, is called first (("add", pos,
    size), ("del", pos, size), ("resize", pos, old, new) or ("drop",)),
    then the window's record is compared with `before`, the table of
    the Window model, if not None; then the questions are asked by the
    slots and by walking; then the record is compared with `after`. The
    program exits with the number of the step, times 10, plus 1 for the
    first comparison, 2 the slots' questions, 3 the walk's, 4 the second
    comparison; or 0."""
    code = [
        '        .include "include/layout.s"',
        "        li    sp, 3 * 19683",
    ]
    data = []
    for i, st in enumerate(steps):
        k, items = st["win"], st["items"]
        words, _ = leaf_words(items)
        code += [
            f"        li    a0, leaf{k}",
            f"        li    a1, image{i}",
            f"        li    a2, {len(words)}",
            "        call  copy",
        ]
        data.append(f"image{i}:\n{block(words)}")
        hook = st.get("hook")
        if hook:
            args = list(hook[1:])
            routine = {
                "add": "fs_slot_add",
                "del": "fs_slot_del",
                "resize": "fs_slot_resize",
            }[hook[0]]
            code.append(f"        li    a0, {k}")
            code += [f"        li    a{j + 1}, {v}" for j, v in enumerate(args)]
            code.append(f"        call  {routine}")
        if st.get("before") is not None:
            code += [
                f"        li    a0, before{i}",
                f"        li    a1, {k}",
                "        call  check",
            ]
            code += [f"        li    t0, {10 * i + 1}", "        bnez  a0, fail"]
            data.append(f"before{i}:\n{block(st['before'])}")
        if not st.get("search", True):
            continue
        rows = question_rows(items, st["keys"])
        data.append(f"asks{i}:\n{block(words_of(rows))}")
        for how, kk in ((2, k), (3, -1)):
            code += [
                f"        li    a0, asks{i}",
                f"        li    a1, {len(rows)}",
                f"        li    a2, leaf{k}",
                f"        li    a3, {kk}",
                f"        li    a4, {st['id']}",
                "        call  ask",
                f"        li    t0, {10 * i + how}",
                "        bnez  a0, fail",
            ]
        code += [
            f"        li    a0, after{i}",
            f"        li    a1, {k}",
            "        call  check",
        ]
        code += [f"        li    t0, {10 * i + 4}", "        bnez  a0, fail"]
        data.append(f"after{i}:\n{block(st['after'])}")
    code += [
        "        li    t0, 0",
        "fail:   li    a1, POWER_PA",
        "        sw    t0, 0(a1)",
    ]
    program = (
        "\n".join(code) + "\n" + SUBS + '        .include "servers/fsd/fs_find.s"\n'
    )
    program += f"        .org  {4 * 19_683}\n"
    program += "found:  .word 0, 0, 0\n"
    program += f"fs_slots: .words {NWIN * FS_SLOT_STRIDE}\n"
    for k in WINS:
        program += f"leaf{k}: .words 6561\n"
    program += "\n".join(data) + "\n"
    done = detrytus(
        "run",
        "--stats",
        "--ram-pages",
        "243",
        "--max-steps",
        "3000000000",
        "-",
        stdin=program,
    )
    m = re.search(r"detrytus: \d+ steps, exit (-?\d+)", done.stderr)
    assert m, done.stderr
    wrong = int(m.group(1))
    if wrong:
        i, how = divmod(wrong, 10)
        what = {
            1: "the array after the call is not the leaf's",
            2: "a search by the slots answered wrongly",
            3: "a search by walking answered wrongly (the test's own model)",
            4: "the array after the searches is not the leaf's",
        }[how]
        raise AssertionError(f"step {i} ({steps[i].get('what')}): {what}")


def new_key(items: list[ITEM], rng: random.Random, where: str) -> tuple[int, ...]:
    """A key that no item has, at the front, the end or anywhere."""
    have = {k for k, _ in items}
    while True:
        if where == "front":
            key = (0, rng.randint(0, 3), rng.randint(0, 9))
        elif where == "end":
            key = (99, rng.randint(0, 3), rng.randint(0, 9))
        else:
            key = (
                rng.randint(1, 30),
                rng.randint(1, 3),
                *[rng.randint(-50, 50) for _ in range(rng.randint(0, 3))],
            )
        if key not in have:
            return key


def make_step(
    w: Window,
    k: int,
    items: list[ITEM],
    new: list[ITEM],
    hook,
    what: str,
    limit=None,
    new_id: bool = False,
    stale: bool = False,
    search: bool = True,
) -> dict:
    """A step: window k's leaf goes from `items` to `new`, the hook told
    first, and what w, the window's model, says its record holds then and
    after the questions."""
    before = None
    if hook == ("drop",):
        # A leaf put in the window: nothing is told, the residency number
        # is another, and the array is made again at the next search.
        hook, new_id = None, True
        w.kind = "none"
    if hook is not None:
        if hook[0] == "add" and w.kind == "valid" and len(items) >= FS_SLOT_CAP:
            w.kind = "off"
        before = None if stale else w.table(new)
    w.id += new_id  # another leaf in the window with no call to drop its array
    step = {"win": k, "items": new, "hook": hook, "before": before, "what": what}
    step["id"] = w.id
    if not search:  # nothing searches the leaf yet: its record is as it was
        return step | {"search": False}
    w.searched(new)
    return step | {"after": w.table(new), "keys": all_keys(new, limit)}


def some_leaf(rng: random.Random, n: int) -> list[ITEM]:
    items = {new_key([], rng, "any"): rng.randint(0, 4) for _ in range(n)}
    return sorted(items.items())


def changing_leaves() -> list[dict]:
    """Random changes to two leaves in two windows, one item at a time,
    as the file server makes them: each item put in, taken out or resized
    announced by its call; now and then a window loaded with another leaf
    (a new residency number); and a leaf cut, or with an item more, with no call,
    as a split changes one."""
    rng = random.Random(201)
    wins = {k: (some_leaf(rng, 6), Window()) for k in WINS}
    steps = []
    for n in range(120):
        # Each window starts as the file server's do: loaded, so no array.
        k = WINS[n] if n < len(WINS) else rng.choice(WINS)
        items, w = wins[k]
        op = (
            "load"
            if n < len(WINS)
            else rng.choice(
                ["add"] * 3
                + ["del"] * 2
                + ["resize"] * 3
                + ["front", "end", "first", "last", "drop", "load", "cut", "extra"]
            )
        )
        new, hook = list(items), None
        if op in ("add", "front", "end", "extra"):
            key = new_key(items, rng, "any" if op in ("add", "extra") else op)
            vlen = rng.randint(0, 5)
            new = sorted([*items, (key, vlen)])
            if op != "extra":  # an item more with no call: a split's other half
                hook = (
                    "add",
                    start_of(new)[new.index((key, vlen))],
                    IT_KEY + len(key) + vlen,
                )
        elif op in ("del", "first", "last") and len(items) > 1:
            at = {"first": 0, "last": len(items) - 1}.get(op) or rng.randrange(
                len(items)
            )
            key, vlen = items[at]
            new = items[:at] + items[at + 1 :]
            hook = ("del", start_of(items)[at], IT_KEY + len(key) + vlen)
        elif op == "cut" and len(items) > 3:
            new = (
                items[: len(items) // 2]
                if rng.random() < 0.5
                else items[len(items) // 2 :]
            )
        elif op == "resize":
            at = rng.choice([0, len(items) - 1, rng.randrange(len(items))])
            key, vlen = items[at]
            nv = rng.choice([v for v in range(0, 7) if v != vlen])
            new = [*items[:at], (key, nv), *items[at + 1 :]]
            hook = (
                "resize",
                start_of(items)[at],
                IT_KEY + len(key) + vlen,
                IT_KEY + len(key) + nv,
            )
        elif op == "load":
            new, hook = some_leaf(rng, rng.randint(4, 12)), ("drop",)
        elif op == "drop":
            hook = ("drop",)
        else:
            continue
        steps.append(make_step(w, k, items, new, hook, f"{op} in window {k}"))
        wins[k] = (new, w)
    return steps


def test_slots_follow_leaves_that_change() -> None:
    run_steps(changing_leaves())


def test_slots_in_a_leaf_of_as_many_items_as_an_array_holds_and_one_more() -> None:
    def leaf(n: int) -> list[ITEM]:
        # 5 words an item: the most a leaf holds is 1 more than the array's.
        return [((i // 7 + 1, i % 7 + 1, 0), 0) for i in range(n)]

    full = leaf(FS_SLOT_CAP)
    extra = sorted([*full, ((1, 1, 1), 1)])
    pos = start_of(extra)[extra.index(((1, 1, 1), 1))]
    k0, k1 = WINS
    a, b = Window(), Window()
    steps = [
        make_step(a, k0, [], [], ("drop",), "an empty leaf"),
        make_step(a, k0, [], leaf(1), ("add", N_ITEMS, 5), "the first item", 8),
        make_step(a, k0, leaf(1), [], ("del", N_ITEMS, 5), "and none again", 8),
        make_step(a, k0, [], full, ("drop",), "as many items as an array holds", 60),
        make_step(a, k0, full, extra, ("add", pos, 6), "one more: no array", 60),
        make_step(a, k0, extra, full, ("del", pos, 6), "and back: still none", 60),
        make_step(a, k0, full, full, ("drop",), "loaded again: an array", 60),
        make_step(b, k1, [], extra, ("drop",), "loaded with one more: none", 60),
    ]
    run_steps(steps)


KEY_MAX = L["KEY_MAX"]
ROOM = L["BLOCK_WORDS"] - N_ITEMS


def verified(words: list[int]) -> bool:
    """The item walk of node.rs's verify (its header checks are made before
    it, and node.rs makes them on whole words): N_COUNT items, 0 to N_USED
    and N_USED at most ROOM; each with room for its two lengths, a key of
    at most KEY_MAX words and a value of at most ROOM, ending at N_USED."""
    padded = words + [0] * (L["BLOCK_WORDS"] + 4 - len(words))
    if not 0 <= padded[N_COUNT] <= padded[N_USED] <= ROOM:
        return False
    end, pos = N_ITEMS + padded[N_USED], N_ITEMS
    for _ in range(padded[N_COUNT]):
        if pos + IT_KEY > end:
            return False
        klen, vlen = padded[pos + IT_KLEN], padded[pos + IT_VLEN]
        if not 0 <= klen <= KEY_MAX or not 0 <= vlen <= ROOM:
            return False
        pos += IT_KEY + klen + vlen
    return pos == end


def leaves_to_verify() -> list[list[int]]:
    """A sound leaf, and leaves like it with one word changed: a length
    past its limit or below 0, a count or a used that is not the items',
    and a leaf of more items than an array holds."""
    rng = random.Random(201)
    words, starts = leaf_words(some_items())
    leaves = [words]
    for _ in range(80):
        w = list(words)
        j = rng.randrange(len(starts))
        what = rng.choice(["klen", "vlen", "count", "used", "cut"])
        if what == "klen":
            w[starts[j] + IT_KLEN] = rng.choice(
                [-1, 0, 1, KEY_MAX, KEY_MAX + 1, 1000, -(10**9)]
            )
        elif what == "vlen":
            w[starts[j] + IT_VLEN] = rng.choice(
                [-1, 0, ROOM, ROOM + 1, 10**6, -(10**9)]
            )
        elif what == "count":
            w[N_COUNT] += rng.choice([-2, -1, 1, 2])
        elif what == "used":
            w[N_USED] += rng.choice([-3, -1, 1, 3])
        else:
            w[N_USED] = starts[j] + rng.randint(0, 3) - N_ITEMS
        leaves.append(w)
    # A header word that fsd's 32-bit usize would read as a sound one:
    # 2^32 + c, or -2^32 + c.
    for what, d in (
        ("count", -(2**32)),
        ("count", 2**32),
        ("used", 2**32),
        ("used", -(2**32)),
    ):
        w = list(words)
        w[N_COUNT if what == "count" else N_USED] += d
        leaves.append(w)
    # A key of KEY_MAX words, and of one more, laid out as the items
    # should be: only the length is wrong.
    for klen in (KEY_MAX, KEY_MAX + 1):
        items = [((1, 1, *range(klen - 2)), 1), ((2, 1), 0)]
        w, _ = leaf_words(items)
        leaves.append(w)
    # The most items an array holds, and one more: 4 words an item.
    for n in (FS_SLOT_CAP, FS_SLOT_CAP + 1):
        items = [((1 + i // 5, 1 + i % 5), 0) for i in range(n)]
        leaves.append(leaf_words(items)[0])
    return leaves


def test_slot_verify_accepts_the_leaves_verify_accepts() -> None:
    cases = leaves_to_verify()
    assert any(verified(w) for w in cases) and not all(verified(w) for w in cases)
    code = ['        .include "include/layout.s"', "        li    sp, 3 * 19683"]
    data = []
    for i, words in enumerate(cases):
        ok = verified(words)
        # An array if the leaf is sound and no more than an array holds.
        if ok and words[N_COUNT] <= FS_SLOT_CAP:
            table = [words[N_COUNT], words[N_USED], *start_of_words(words)]
        else:
            table = [SL_OFF]
        code += [
            "        li    a0, leaf",
            f"        li    a1, image{i}",
            f"        li    a2, {len(words)}",
            "        call  copy",
            "        li    a0, leaf",
            "        li    a1, 0",
            "        li    a2, found",
            "        call  fs_slot_verify",
            f"        li    t0, {10 * i + 1}",
            f"        li    t1, {int(ok)}",
            "        bne   a0, t1, fail",
            f"        li    a0, table{i}",
            "        li    a1, 0",
            "        call  check",
            f"        li    t0, {10 * i + 2}",
            "        bnez  a0, fail",
        ]
        data += [f"image{i}:\n{block(words)}", f"table{i}:\n{block(table)}"]
    code += [
        "        li    t0, 0",
        "fail:   li    a1, POWER_PA",
        "        sw    t0, 0(a1)",
    ]
    program = (
        "\n".join(code) + "\n" + SUBS + '        .include "servers/fsd/fs_find.s"\n'
    )
    program += f"        .org  {4 * 19_683}\nfound:  .word 0, 0, 0\n"
    program += f"fs_slots: .words {NWIN * FS_SLOT_STRIDE}\nleaf: .words 6561\n"
    program += "\n".join(data) + "\n"
    done = detrytus(
        "run",
        "--stats",
        "--ram-pages",
        "243",
        "--max-steps",
        "3000000000",
        "-",
        stdin=program,
    )
    m = re.search(r"detrytus: \d+ steps, exit (-?\d+)", done.stderr)
    assert m, done.stderr
    i, how = divmod(int(m.group(1)), 10)
    assert not how, f"case {i}: " + ("answer" if how == 1 else "array") + " wrong"


def start_of_words(words: list[int]) -> list[int]:
    """Where each of a sound leaf's items starts."""
    starts, pos = [], N_ITEMS
    for _ in range(words[N_COUNT]):
        starts.append(pos)
        pos += IT_KEY + words[pos + IT_KLEN] + words[pos + IT_VLEN]
    return starts


def test_an_array_of_another_leaf_is_not_used_though_no_call_dropped_it() -> None:
    """A missed drop: the window's leaf is another, with the same N_COUNT
    and N_USED and items of other sizes (a pair of values swapped), so
    that the count and used checks see nothing; its residency number, which the
    server gives each leaf put in a window, is another, and that is all
    there is to see."""
    vlens = [0, 2, 1, 0, 3, 1, 0, 2]
    a = [((1, 1, i), v) for i, v in enumerate(vlens)]
    b = list(a)
    b[1], b[2] = (a[1][0], a[2][1]), (a[2][0], a[1][1])
    wa, wb = leaf_words(a)[0], leaf_words(b)[0]
    assert wa[N_COUNT] == wb[N_COUNT] and wa[N_USED] == wb[N_USED] and wa != wb
    w = Window()
    run_steps(
        [
            make_step(w, WINS[0], [], a, ("drop",), "a leaf loaded"),
            make_step(
                w, WINS[0], a, b, None, "another, its array not dropped", new_id=True
            ),
            make_step(w, WINS[0], b, a, None, "and the first again", new_id=True),
        ]
    )


def test_slot_verify_writes_no_other_record_for_a_leaf_with_a_count_below_0() -> None:
    """A count of -2^32 + n read as n to the Rust fsd's 32-bit usize, so its
    check of the header passed it; the assembly must refuse it itself, or
    its walk keeps an entry for each of n items in the next window's record
    (or past the last, for the last window). From Granny's review."""
    for count in (-(2**32) + 1500, -(2**32) + 300, 1500):  # the last: a control
        n = 1500
        words, _ = leaf_words([((1, i), 0) for i in range(n)])
        words[N_COUNT] = count
        stride = FS_SLOT_STRIDE
        pattern = [-1, 0, 4242, *range(1, stride - 2)]
        guard = list(range(500, 500 + stride))
        program = f"""
        .include "include/layout.s"
        li    sp, 3 * 19683
        li    t0, 1
        li    t1, found
        sw    t0, 6(t1)
        li    a0, leaf
        li    a1, image
        li    a2, {len(words)}
        call  copy
        li    a0, fs_slots + {3 * stride}
        li    a1, pattern
        li    a2, {stride}
        call  copy
        li    a0, leaf                 # window 0: the next record must stay
        li    a1, 0
        li    a2, found
        call  fs_slot_verify
        li    a0, fs_slots + {3 * stride}
        li    a1, pattern
        li    a2, {stride}
        call  same
        li    t0, 1
        bnez  a0, fail
        li    a0, leaf                 # the last window: what follows must stay
        li    a1, {NWIN - 1}
        li    a2, found
        call  fs_slot_verify
        li    a0, after
        li    a1, guard
        li    a2, {stride}
        call  same
        li    t0, 2
        bnez  a0, fail
        li    t0, 0
fail:   li    a1, POWER_PA
        sw    t0, 0(a1)

# same(a, b, n): 0 if the n words at a are those at b.
same:   beqz  a2, 2f
1:      lw    t0, 0(a0)
        lw    t1, 0(a1)
        bne   t0, t1, 3f
        addi  a0, a0, 3
        addi  a1, a1, 3
        addi  a2, a2, -1
        bnez  a2, 1b
2:      li    a0, 0
        ret
3:      li    a0, 1
        ret
{SUBS}
        .include "servers/fsd/fs_find.s"
        .org  {4 * 19_683}
found:  .word 0, 0, 0
fs_slots: .words {NWIN * stride}
after:
{block(guard)}leaf: .words 6561
image:
{block(words)}pattern:
{block(pattern)}guard:
{block(guard)}"""
        done = detrytus(
            "run",
            "--stats",
            "--ram-pages",
            "243",
            "--max-steps",
            "300000000",
            "-",
            stdin=program,
        )
        m = re.search(r"detrytus: \d+ steps, exit (-?\d+)", done.stderr)
        assert m, done.stderr
        wrong = int(m.group(1))
        assert wrong != 1, f"count {count}: window 0 wrote into window 1's record"
        assert wrong != 2, f"count {count}: the last window wrote past fs_slots"
        assert wrong == 0, done.stderr


def run_program(body: str, data: str) -> int:
    program = (
        '        .include "include/layout.s"\n        li    sp, 3 * 19683\n'
        + body
        + "        li    t0, 0\nfail:   li    a1, POWER_PA\n        sw    t0, 0(a1)\n"
        + SUBS
        + '        .include "servers/fsd/fs_find.s"\n'
        + f"        .org  {4 * 19_683}\nfound:  .word 0, 0, 0\n"
        + f"fs_slots: .words {NWIN * FS_SLOT_STRIDE}\nleaf: .words 6561\n"
        + data
    )
    done = detrytus(
        "run",
        "--stats",
        "--ram-pages",
        "243",
        "--max-steps",
        "300000000",
        "-",
        stdin=program,
    )
    m = re.search(r"detrytus: \d+ steps, exit (-?\d+)", done.stderr)
    assert m, done.stderr
    return int(m.group(1))


def test_a_residency_that_will_not_match_is_walked_not_answered() -> None:
    """What sys::find (win.tst's caller) relies on: when fs_slot_verify's
    array is for another residency than fs_find's (a number cut to 32 bits
    on one side, say), fs_find keeps saying 1, and a k of NWIN walks, to the
    right answer. The Tryst that makes the third call is not run here (the
    bare machine cannot run it): see sys.tst find."""
    items = some_items()
    words, _ = leaf_words(items)
    rows = question_rows(items, all_keys(items, 10))
    body = f"""
        li    a0, leaf
        li    a1, image
        li    a2, {len(words)}
        call  copy
        li    t1, found
        li    t0, 5
        sw    t0, 6(t1)                # the array is made for residency 5
        li    a0, leaf
        li    a1, 0
        li    a2, found
        call  fs_slot_verify
        li    t1, found
        li    t0, 7                    # and asked for 7: never the same
        sw    t0, 6(t1)
        li    s6, 0
2:      li    t0, 20
        bge   s6, t0, 4f               # twice is enough: ask a few times
        li    a0, leaf
        li    a1, found + 6
        li    a2, 1
        li    a3, 0
        li    a4, found
        li    a5, 0
        call  fs_find
        li    t0, 1
        beqz  a0, fail                 # it answered: by a stale array
        li    t1, found
        li    t0, 5
        sw    t0, 6(t1)
        li    a0, leaf
        li    a1, 0
        li    a2, found
        call  fs_slot_verify
        li    t1, found
        li    t0, 7
        sw    t0, 6(t1)
        addi  s6, s6, 1
        j     2b
4:      li    a0, asks
        li    a1, {len(rows)}
        li    a2, leaf
        li    a3, {NWIN}               # no window: the walk
        li    a4, 7
        call  ask
        li    t0, 2
        bnez  a0, fail
"""
    data = f"image:\n{block(words)}asks:\n{block(words_of(rows))}"
    assert run_program(body, data) == 0


def test_an_item_put_in_a_cut_leaf_before_any_search_is_searched_right() -> None:
    """A split cuts a leaf (no call) and node::insert tells the store of
    the item it puts in the cut half, with nothing searched in between: the
    call finds the record still the whole leaf's, and the search that
    follows must see N_COUNT and N_USED differ from it. Both halves of a
    cut, and an item at the front, in the middle and at the end."""
    rng = random.Random(7)
    for where in ("front", "any", "end"):
        whole = some_leaf(rng, 12)
        for keep in (whole[:6], whole[6:]):
            key = new_key(keep, rng, where)
            more = sorted([*keep, (key, 2)])
            at = start_of(more)[more.index((key, 2))]
            w = Window()
            k = WINS[0]
            run_steps(
                [
                    make_step(w, k, [], whole, ("drop",), "the leaf"),
                    make_step(w, k, whole, keep, None, "cut", search=False),
                    make_step(
                        w,
                        k,
                        keep,
                        more,
                        ("add", at, IT_KEY + len(key) + 2),
                        "an item",
                        stale=True,
                    ),
                ]
            )


def del_one(n: int, at: int | None) -> tuple[int, int]:
    """(steps, exit) of a leaf of n items, whose array fs_slot_verify makes,
    with item `at` taken out by fs_slot_del (None: not called). The exit
    is 0 if the record then holds n - 1 items (n with no call) and used
    shrank by the item's words."""
    items = [((i // 7 + 1, i % 7 + 1, 0), 0) for i in range(n)]
    words, starts = leaf_words(items)
    size = IT_KEY + 3
    call = ""
    if at is not None:
        call = f"""
        li    a0, 0
        li    a1, {starts[at]}
        li    a2, {size}
        call  fs_slot_del
"""
    gone = int(at is not None)
    body = f"""
        li    t0, 1
        li    t1, found
        sw    t0, 6(t1)                # the window's residency number
        li    a0, leaf
        li    a1, image
        li    a2, {len(words)}
        call  copy
        li    a0, leaf
        li    a1, 0
        li    a2, found
        call  fs_slot_verify
        beqz  a0, fail                 # the leaf is sound: 1
{call}
        li    t1, fs_slots
        lw    t2, 0(t1)
        li    t0, 1
        li    t3, {n - gone}
        bne   t2, t3, fail             # its items
        lw    t2, 3(t1)
        li    t3, {words[N_USED] - gone * size}
        bne   t2, t3, fail             # their words
"""
    program = (
        '        .include "include/layout.s"\n        li    sp, 3 * 19683\n'
        + body
        + "        li    t0, 0\nfail:   li    a1, POWER_PA\n        sw    t0, 0(a1)\n"
        + SUBS
        + '        .include "servers/fsd/fs_find.s"\n'
        + f"        .org  {4 * 19_683}\nfound:  .word 0, 0, 0\n"
        + f"fs_slots: .words {NWIN * FS_SLOT_STRIDE}\nleaf: .words 6561\n"
        + f"image:\n{block(words)}"
    )
    done = detrytus(
        "run",
        "--stats",
        "--ram-pages",
        "243",
        "--max-steps",
        "300000000",
        "-",
        stdin=program,
    )
    m = re.search(r"detrytus: (\d+) steps, exit (-?\d+)", done.stderr)
    assert m, done.stderr
    return int(m[1]), int(m[2])


def test_slot_del_of_the_last_of_a_full_array_does_not_walk_it() -> None:
    """The slot is found by a binary search: a few dozen steps for a leaf of
    a thousand items, where a walk from the first took four thousand."""
    n = 1000
    base, ok = del_one(n, None)
    assert ok == 0
    steps, ok = del_one(n, n - 1)
    assert ok == 0
    assert steps - base < 800, f"fs_slot_del took {steps - base} steps"
    # The first, whose shift takes every other entry, is right too.
    assert del_one(n, 0)[1] == 0


def no_slot_step(w: Window, k: int, items: list[ITEM], pos: int, what: str) -> dict:
    """A del of a pos no item starts at: the call leaves the window's record
    SL_NONE, and the next search makes the array again."""
    step = make_step(
        w, k, items, items, ("del", pos, 5), what, stale=True
    )  # no array comparison made by make_step: the record is SL_NONE after
    return step | {"before": [SL_NONE]}


def test_slot_del_takes_out_each_place_of_a_leaf_and_refuses_a_pos_with_no_slot() -> (
    None
):
    def leaf(n: int) -> list[ITEM]:
        return [((i + 1, 1, 0), 0) for i in range(n)]

    k = WINS[0]
    w = Window()
    items = leaf(9)
    steps = [make_step(w, k, [], items, ("drop",), "a leaf of nine items", 30)]
    cur = items
    # the last, the first, the middle, one before the last
    for step in range(4):
        n = len(cur)
        at = (n - 1, 0, n // 2, n - 2)[step]
        new = cur[:at] + cur[at + 1 :]
        steps.append(
            make_step(
                w,
                k,
                cur,
                new,
                ("del", start_of(cur)[at], IT_KEY + 3),
                f"item {at} of {len(cur)} out",
                30,
            )
        )
        cur = new
    # a pos between two items, before the first, and past the last
    for pos in (start_of(cur)[1] + 1, N_ITEMS - 1, start_of(cur)[-1] + 99):
        steps.append(no_slot_step(w, k, cur, pos, f"no slot at {pos}"))
    # down to one item and then none
    while len(cur) > 1:
        new = cur[1:]
        steps.append(
            make_step(
                w,
                k,
                cur,
                new,
                ("del", start_of(cur)[0], IT_KEY + 3),
                f"the first of {len(cur)}",
                30,
            )
        )
        cur = new
    steps.append(
        make_step(w, k, cur, [], ("del", N_ITEMS, IT_KEY + 3), "the only item", 30)
    )
    steps.append(no_slot_step(w, k, [], N_ITEMS, "an empty array"))
    run_steps(steps)


def test_slot_del_of_a_pos_just_taken_out_leaves_the_record_none() -> None:
    """The last item goes, and then a del names its pos again. The entry
    past the new last still holds that pos (the shift leaves it), so a
    search that reads past SL_N would take it for a slot: the record must
    go SL_NONE, as for any pos no slot has."""
    items: list[ITEM] = [((i + 1, 1, 0), 0) for i in range(3)]
    k = WINS[0]
    w = Window()
    last = start_of(items)[-1]
    steps = [
        make_step(w, k, [], items, ("drop",), "a leaf of three", 30),
        make_step(
            w, k, items, items[:2], ("del", last, IT_KEY + 3), "the last out", 30
        ),
        no_slot_step(w, k, items[:2], last, "its pos again"),
    ]
    run_steps(steps)
