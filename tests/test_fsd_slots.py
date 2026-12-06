"""The file server's slot arrays (user/fs_find.s, win.rs, #201), through
the shell: a directory made, changed and read back by name and in order,
so that a search by a stale array, in a window the server kept between
calls or changed within one, answers wrongly. The names are put in a
shuffled order, so that each lands in the middle of a leaf, at its start
and at its end; enough of them that the leaves split."""

import random

import pytest

from tests.kernel import ROOT, assemble_file, run_image
from tests.test_shell_files import disk

NAMES = 330  # two leaves' worth and a little more, a directory entry and an inode each


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def name(n: int) -> str:
    return f"f{n:04}"


def text(n: int, version: int = 0) -> str:
    return "x" * (1 + (n * 7 + version * 13) % 17)


class Session:
    """A script for the shell and the console it should leave."""

    def __init__(self) -> None:
        self.typed: list[str] = []
        self.expected: list[str] = []

    def do(self, line: str, said: str = "") -> None:
        self.typed.append(line)
        self.expected.append(f"$ {line}\n{said}")

    def write(self, n: int, version: int = 0) -> None:
        self.do(f"write d/{name(n)} {text(n, version)}")

    def read_all(self, present: dict[int, int], absent: list[int]) -> None:
        """Every name by cat, in no order, the absent ones too, and the
        directory's listing, which is in order."""
        order = list(present)
        random.Random(len(present)).shuffle(order)
        for n in order:
            self.do(f"cat d/{name(n)}", text(n, present[n]) + "\n")
        for n in absent:
            self.do(f"cat d/{name(n)}", f"sh: d/{name(n)}: no such file or directory\n")
        # What is before the first and after the last, and between.
        for odd in ("a", "f", "f0000x", "zzz"):
            self.do(f"cat d/{odd}", f"sh: d/{odd}: no such file or directory\n")
        listing = "".join(
            f"{len(text(n, v)) + 1} {name(n)}\n" for n, v in sorted(present.items())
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
    got = result.after_boot.split("trylobite: process 7 exited")[0]
    want = "".join(session.expected) + "$ \n"
    if got != want:
        for i, (a, b) in enumerate(
            zip(got.splitlines(), want.splitlines(), strict=False)
        ):
            assert a == b, f"line {i}: got {a!r}, wanted {b!r}"
    assert got == want


def test_names_read_back_after_creates_deletes_rewrites_and_splits(shell):
    s = Session()
    order = list(range(NAMES))
    random.Random(201).shuffle(order)
    present: dict[int, int] = {}
    for n in order:
        s.write(n)
        present[n] = 0
        if len(present) in (1, 2, 40):  # a leaf as it fills: a few items, and some
            s.read_all(present, [])
    s.read_all(present, [])
    # Take away a third, from the start, the end and between: a leaf
    # that shrinks, and its items after the gap.
    gone = sorted({*random.Random(7).sample(range(NAMES), NAMES // 3), 0, NAMES - 1})
    for n in gone:
        s.do(f"rm d/{name(n)}")
        del present[n]
    s.read_all(present, gone[::5])
    # Put some back, another size, and rewrite others longer and shorter:
    # an inline value that grows or shrinks in its leaf, items after it moved.
    for n in gone[::2]:
        s.write(n, 1)
        present[n] = 1
    for n in random.Random(9).sample(sorted(present), NAMES // 4):
        s.write(n, 2)
        present[n] = 2
    s.read_all(present, [n for n in gone if n not in present][::3])
    run(s, shell)
