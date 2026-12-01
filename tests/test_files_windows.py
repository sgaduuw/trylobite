"""The file server's block windows (user/rust/fsd/src/win.rs): a call
that changes more nodes than there are windows (NWIN) writes some of them
early, before the commit, each sealed so that it reads back sound when
the commit seals the tree. Unsealed, the commit's read of one fails: the
call fails with E_IO and is undone, and the next call mounts the disk
again."""

import struct

import pytest

from tests.kernel import new_disk
from tests.test_files import report, run, said, string
from tests.test_files_rename import rename
from tools import fs
from tools.fs import BLOCK_BYTES, PAGE, Filesystem

L = fs.L
# Entries in each of /s and /t: enough that the root has three children,
# so that the rename below changes leaves under each of them (measured
# 2026-12-01: 14,000 gave two, and nine nodes on the rename's paths).
ENTRIES = 26_000
# 711 blocks in use when made (measured 2026-12-01); the rest is room for
# the host tool's commits and the rename's.
BLOCKS = 1_000
LONGEST = L["NAME_MAX"] - 1  # code points: the fewest entries a node holds


def name(prefix: str, k: int) -> str:
    return f"{prefix}{k:06}".ljust(LONGEST, "q")


# A file in the middle of /s, its inode among the entries' inodes, over a
# file of /t made before them all, its inode before theirs.
FROM = "/s/" + name("a", ENTRIES // 2)
TO = "/t/" + name("m", 0)


@pytest.fixture(scope="module")
def big() -> Filesystem:
    """The disk, made once by the host tool: /t's names on both sides of
    TO's, so that its entry is not next to /t's inode."""
    made = Filesystem.new(BLOCKS)
    made.batch([("mkdir", "/s"), ("mkdir", "/t")])
    made.write(TO, "")
    half = ENTRIES // 2

    def entries(ks: range) -> list[tuple[str, ...]]:
        out = []
        for k in ks:
            if k != half:
                out.append(("mkdir", "/s/" + name("a", k)))
            out.append(("mkdir", "/t/" + name("a" if k % 2 == 0 else "z", k)))
        return out

    made.batch(entries(range(1, half)))
    made.write(FROM, "")
    made.batch(entries(range(half, ENTRIES)))
    return made


def dirent(directory: int, text: str) -> list[int]:
    """A directory entry's key: three code points a word, the first the
    most significant (lib/rust/tryfs key.rs, pack)."""
    cps = [ord(c) for c in text]
    cps += [0] * (-len(cps) % 3)
    words = [
        (cps[i] * PAGE + cps[i + 1]) * PAGE + cps[i + 2] for i in range(0, len(cps), 3)
    ]
    return [directory, L["K_DIRENT"], *words]


def inode(number: int) -> list[int]:
    return [number, L["K_INODE"]]


def node(disk, b: int) -> fs.Block:
    disk.seek(b * BLOCK_BYTES)
    return fs.Block(list(struct.unpack(f"<{PAGE}h", disk.read(BLOCK_BYTES))))


def word(block: fs.Block, i: int) -> int:
    return block.word(L["BLOCK_W0"] + 3 * i)


def items(block: fs.Block):
    """A node's items, in key order: (key, value)."""
    pos = L["N_ITEMS"]
    end = pos + word(block, L["N_USED"])
    while pos < end:
        klen, vlen = word(block, pos + L["IT_KLEN"]), word(block, pos + L["IT_VLEN"])
        at = pos + L["IT_KEY"]
        yield (
            [word(block, at + i) for i in range(klen)],
            [word(block, at + klen + i) for i in range(vlen)],
        )
        pos = at + klen + vlen


def path_to(disk, root: int, key: list[int]) -> list[int]:
    """The nodes from the root down to the leaf that holds key, and the
    leaf's item count. A list compares as a key does: word by word, the
    shorter first when it starts the longer."""
    path = [root]
    while True:
        block = node(disk, path[-1])
        if word(block, L["N_LEVEL"]) == 0:
            return [*path, word(block, L["N_COUNT"])]
        children = list(items(block))
        below = [v for k, v in children if k <= key] or [children[0][1]]
        path.append(below[-1][L["CH_BLOCK"]])


def test_a_call_that_changes_more_nodes_than_windows_writes_some_early(big):
    on = (new_disk(), BLOCKS)
    big.save(on[0])
    s, t = big.lookup("/s"), big.lookup("/t")
    moved, gone = big.lookup(FROM), big.lookup(TO)
    # Every record the rename changes, and so every node on its path: the
    # entry it takes out, the one it replaces, both directories' inodes,
    # the inode that goes and the one that moves.
    keys = [
        dirent(s, FROM.split("/")[-1]),
        dirent(t, TO.split("/")[-1]),
        inode(s),
        inode(t),
        inode(gone),
        inode(moved),
    ]
    root = big.info()["root"]
    with open(on[0], "rb") as disk:
        paths = [path_to(disk, root, k) for k in keys]
    changed = {b for p in paths for b in p[:-1]}
    # More than the windows hold, none of them left empty to be dropped:
    # some must be written before the commit.
    assert len(changed) > L["NWIN"], paths
    assert all(p[-1] > 1 for p in paths), paths
    program = report(rename("from", "to"), data=string("from", FROM) + string("to", TO))
    # The mount at the first call reads every node: with the rename, it
    # took 106,274,466 steps (measured 2026-12-01).
    assert said(run(program, disk=on, max_steps=200_000_000)) == [0]
    made = Filesystem.load(on[0])  # mounted afresh and checked
    assert made.lookup(FROM) is None and made.lookup(TO) == moved
