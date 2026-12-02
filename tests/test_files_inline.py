"""The file server keeps a small file inline, in its leaf, and reads,
writes and runs it there (user/rust/fsd, lib/rust/tryfs inline.rs): a
file of at most INLINE_MAX trytes takes no data block, one written past
that moves to a block in the same call, and a small program runs from
its leaf as one in blocks does. The leaf's own sum covers the file's
trytes, so damage to them is never served."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tests.test_files import disk, disk_program, open_, read, report, run, string
from tests.test_files_data import bad_sums, numbers
from tools import fs
from tools.fs import PAGE, Filesystem

L = fs.L
INLINE_MAX, E_IO = L["INLINE_MAX"], L["E_IO"]


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def console(shell, typed: str, on, max_steps: int = 15_000_000) -> str:
    """Everything the run printed, without the kernel's line for each
    program that exits, which comes between a command and the prompt."""
    result = run_image(shell, input=typed, disk=on, max_steps=max_steps)
    assert result.exit_code == 0, result.console
    return re.sub(r"trylobite: process \d+ exited with code 0\n", "", result.console)


def inline(made: Filesystem, path: str) -> bool:
    """Whether path is a file of some trytes kept inline: no data block."""
    node = made.stat(path)
    return node.size > 0 and node.blocks == 0 and node.data == []


def test_a_small_file_written_by_the_shell_reads_back_and_takes_no_block(shell):
    on = bin_disk(etc_init="")
    out = console(shell, "echo kept in the leaf > f\ncat f\nstat f\n", on)
    assert "$ cat f\nkept in the leaf\n" in out, out
    # stat's block count is the server's (blocks_of): none for its data.
    assert "Blocks: 0" in out.split("$ stat f", 1)[1], out
    made = Filesystem.load(on[0])
    assert inline(made, "f")
    assert made.read("f") == "kept in the leaf\n"


def test_appending_across_the_inline_limit_keeps_every_line(shell):
    # Lines of 200 characters and their newline, appended one a command,
    # so that the eleventh append (2,211 trytes) is the one that moves
    # the file to a block, with ten lines already inline.
    lines = [chr(ord("a") + k) * 200 for k in range(12)]
    assert 10 * 201 <= INLINE_MAX < 11 * 201, "precondition: the eleventh moves"
    on = bin_disk(etc_init="")
    typed = "".join(f"echo {line} >> f\ncat f\n" for line in lines)
    # 65,166,643 steps on one hart (2026-12-02), each command a spawn.
    out = console(shell, typed, on, max_steps=90_000_000)
    for k, line in enumerate(lines):
        so_far = "".join(f"{x}\n" for x in lines[: k + 1])
        assert f"$ echo {line} >> f\n$ cat f\n{so_far}$ " in out, (k, out)
    made = Filesystem.load(on[0])  # checked whole, as fsck checks it
    assert made.read("f") == "".join(f"{x}\n" for x in lines)
    assert made.stat("f").blocks == 1, "precondition: it moved to a block"


TINY = """
        la    a1, msg
        li    a0, SYS_PUTS
        sys
        li    a0, SYS_EXIT
        li    a1, 0
        sys
msg:    .string "a program from a leaf\\n"
"""


def test_a_small_program_stored_inline_runs(shell):
    on = bin_disk(etc_init="")
    made = Filesystem.load(on[0])
    made.write_trytes("tiny", disk_program(TINY))
    made.save(on[0])
    assert inline(made, "tiny"), "precondition: the host tool kept it inline"
    out = console(shell, "/tiny\ncp /tiny /copy\n/copy\n", on)
    # As put on the disk by the host tool, and as copied by the file
    # server's own writes.
    assert "$ /tiny\na program from a leaf\n" in out, out
    assert "$ /copy\na program from a leaf\n" in out, out
    assert inline(Filesystem.load(on[0]), "copy")


def leaves_holding(on, text: str) -> list[int]:
    """The blocks of the disk whose trytes hold text's code points in a
    row: an inline file's leaf, and the older tree's copy of it."""
    want = [ord(c) for c in text]
    found = []
    for b, block in enumerate(fs.read_blocks(on[0])):
        t = block.trytes
        if any(t[i : i + len(want)] == want for i in range(len(t) - len(want) + 1)):
            found.append(b)
    return found


def test_a_damaged_inline_file_is_never_served():
    # The file is put first and another after it, so that both trees the
    # superblocks name hold its leaf, each a copy: one tryte of the file
    # is changed in each. The leaf's sum covers it, so mounting checks it
    # (every node is checked as the tree is walked), and with both trees
    # damaged nothing is served: each call fails E_IO, naming a leaf, and
    # the changed text is never read.
    text = "inline and covered by the leaf's sum\n"
    on = disk(f=text, g="written after f\n")
    assert inline(Filesystem.load(on[0]), "f"), "precondition: f is inline"
    leaves = leaves_holding(on, text)
    assert len(leaves) >= 2, "precondition: both trees hold the leaf"
    blocks = fs.read_blocks(on[0])
    want = [ord(c) for c in text]
    for b in leaves:
        t = blocks[b].trytes
        i = next(i for i in range(len(t)) if t[i : i + len(want)] == want)
        t[i + 3] += 1  # "inline" becomes "inlioe"
    fs.write_blocks(on[0], blocks)
    program = report(
        open_("p"),
        read(0, 40),
        open_("p"),
        data=string("p", "f"),
    )
    result = run(program, disk=on)
    assert numbers(result) == [E_IO, L["E_BADF"], E_IO]
    named = bad_sums(result.console)
    assert len(named) == 2 and set(named) <= set(leaves), (named, leaves)
    assert "inlioe" not in result.console


def test_a_large_file_still_reads_back(shell):
    # Three blocks, copied by cp a chunk a write: its first writes are
    # inline, the one past INLINE_MAX moves it to block 0, and the rest
    # go to blocks as before.
    text = "".join(f"{k:05} of a file of three blocks\n" for k in range(1250))
    assert 2 * PAGE < len(text) < 3 * PAGE, "precondition: three blocks"
    on = bin_disk(etc_init="", big=text)
    # 9,899,535 steps on one hart (2026-12-02, detrytus --stats), cp
    # writing 6,561 trytes a call (io::copy's COPY_CHUNK), each a commit;
    # about a tenth to spare.
    out = console(shell, "cp big copy\nwc copy\n", on, max_steps=11_000_000)
    assert f"$ wc copy\n1250 8750 {len(text)} copy\n" in out, out
    made = Filesystem.load(on[0])
    assert made.read("copy") == text
    assert made.stat("copy").blocks == 3
