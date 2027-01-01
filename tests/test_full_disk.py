"""A full disk, from the shell: the file server keeps a reserve (see
tools/fs.py `info()["reserve"]`) that ordinary writes cannot take, so a
disk that has refused writes still serves reads and starts programs,
and deleting gives room back at once."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tools import fs
from tools.fs import Filesystem

FILL = ROOT / "tests" / "fill.tst"


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def said(shell, typed: str, disk) -> list[str]:
    """The lines the shell and its programs printed after the boot,
    without the kernel's."""
    result = run_image(shell, input=typed, disk=disk, max_steps=200_000_000)
    assert result.exit_code == 0, result.console
    return re.sub(r"trylobite: [^\n]*\n", "", result.after_boot).splitlines()


def df_rows(lines: list[str]) -> list[list[int]]:
    return [
        [int(n.rstrip("%")) for n in line.split()[1:7]]
        for line in lines
        if line.startswith("disk0")
    ]


def test_a_full_disk_refuses_writes_serves_reads_and_recovers_by_rm(shell):
    disk = bin_disk(programs=(FILL,), notes="hello\n")
    blocks = disk[1]
    info = Filesystem(disk[0].read_bytes()).info()
    reserve = info["reserve"]
    assert reserve == blocks // fs.L["RESERVE_SHARE"] == 5  # what it exists for
    out = said(
        shell,
        "fill /fill\ncat notes\nhello\ndf\nrm /fill\ndf\nwrite more again\ncat more\n",
        disk,
    )
    text = "\n".join(out)
    refused = out.index("fill: /fill: no space left")
    n = int(out[refused + 1])  # the blocks fill got in
    assert n > 0, text  # or growing system programs make the bounds pass
    # The system programs take most of 150 blocks, so what is left to
    # fill is `free`; it fills all but the reserve and the path the last
    # commits need (a few blocks), whatever the programs weigh.
    free = len(info["free"])
    assert free - reserve - 4 <= n <= free - reserve, (n, free, reserve, text)
    # The read, then a program started from the disk, on a full disk.
    # Smoke checks here: the fill leaves free the path an access time
    # needs. Their guard is reserve_tests' access-time tests. The release
    # is guarded by the second df, not by the write after rm.
    assert out[out.index("$ cat notes") + 1] == "hello", text
    assert out[out.index("$ hello") + 1] == "hello from a balanced-ternary machine", (
        text
    )
    full, freed = df_rows(out)
    # The fill stops when a block and the copies of its path (one leaf,
    # and the root on a taller tree) no longer fit beside the reserve,
    # and the commit before gave its old path back, so at most that path
    # is left over the reserve, and a commit never leaves free at or below
    # the reserve (Fs::commit), so at least one.
    assert 1 <= full[2] <= 2, text
    assert freed[2] >= n, text  # fill's blocks came back at once
    assert out[out.index("$ cat more") + 1] == "again", text
    made = Filesystem.load(disk[0])  # checked as it loads
    made.check()
    assert "fill" not in [name for name, _ in made.listdir("/")]
