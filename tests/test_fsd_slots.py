"""The file server's slot arrays (servers/fsd/fs_find.s, win.tst, #201), through
the shell: a directory made, changed and read back by name and in order,
so that a search by a stale array, in a window the server kept between
calls or changed within one, answers wrongly. The names are put in a
shuffled order, so that each lands in the middle of a leaf, at its start
and at its end; enough of them that the leaves split."""

import random

import pytest

from tests.kernel import ROOT, assemble_file, run_image
from tests.test_shell_files import disk

NAMES = 330  # two leaves' worth and a little more: an entry and an inode each


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def name(n: int) -> str:
    return f"f{n:04}"


def text(n: int, version: int) -> str:
    return "x" * (1 + (n * 7 + version * 13) % 17)


class Session:
    """A script for the shell, the console it should leave, and what each
    file of /d holds by then."""

    def __init__(self) -> None:
        self.typed: list[str] = []
        self.expected: list[str] = []
        self.files: dict[int, str] = {}

    def do(self, line: str, said: str = "") -> None:
        self.typed.append(line)
        self.expected.append(f"$ {line}\n{said}")

    def write(self, n: int, version: int = 0) -> None:
        self.do(f"write d/{name(n)} {text(n, version)}")
        self.files[n] = text(n, version) + "\n"

    def append(self, n: int) -> None:
        """The inline value of its inode grows in its leaf: the items after
        it are moved along."""
        self.do(f"pwd >> d/{name(n)}")
        self.files[n] += "/\n"

    def remove(self, n: int) -> None:
        self.do(f"rm d/{name(n)}")
        del self.files[n]

    def read_all(self, absent: list[int]) -> None:
        """Every name by cat, in no order, the absent ones too, names
        before the first, after the last and between, and then the
        directory's listing, which is in order."""
        order = list(self.files)
        random.Random(len(order)).shuffle(order)
        for n in order:
            self.do(f"cat d/{name(n)}", self.files[n])
        for n in absent:
            self.do(f"cat d/{name(n)}", f"sh: d/{name(n)}: no such file or directory\n")
        for odd in ("a", "f", "f0000x", "zzz"):
            self.do(f"cat d/{odd}", f"sh: d/{odd}: no such file or directory\n")
        listing = "".join(
            f"{len(c)} {name(n)}\n" for n, c in sorted(self.files.items())
        )
        self.do("ls d", listing)


def run(session: Session, shell) -> None:
    result = run_image(
        shell,
        input="\n".join([*session.typed, ""]),
        disk=disk(400, dirs=("d",)),
        max_steps=3_000_000_000,
    )
    assert result.exit_code == 0, result.console
    got = result.after_boot.split("trylobite: process 8 exited")[0]
    want = "".join(session.expected) + "$ \n"
    if got != want:
        lines = zip(got.splitlines(), want.splitlines(), strict=False)
        for i, (a, b) in enumerate(lines):
            assert a == b, f"line {i}: got {a!r}, wanted {b!r}"
    assert got == want


def test_names_read_back_after_creates_deletes_rewrites_and_splits(shell):
    s = Session()
    order = list(range(NAMES))
    random.Random(201).shuffle(order)
    for n in order:
        s.write(n)
        if len(s.files) in (1, 2, 40):  # a leaf as it fills: a few items, then some
            s.read_all([])
    s.read_all([])
    # Take away a third, from the start, the end and between: a leaf
    # that shrinks, and its items after the gap.
    gone = sorted({*random.Random(7).sample(range(NAMES), NAMES // 3), 0, NAMES - 1})
    for n in gone:
        s.remove(n)
    s.read_all(gone[::5])
    # Put some back, another size, and rewrite others at other sizes, and
    # grow others where they are: values that change size in their leaf.
    for n in gone[::2]:
        s.write(n, 1)
    for n in random.Random(9).sample(sorted(s.files), NAMES // 4):
        s.write(n, 2)
    for n in random.Random(11).sample(sorted(s.files), NAMES // 4):
        s.append(n)
        s.append(n)
    s.read_all([n for n in gone if n not in s.files][::3])
    run(s, shell)
