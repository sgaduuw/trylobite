"""The file server reads, writes and runs programs through the data sums
(servers/fsd, crates/tryfs data.rs): a block whose trytes are not
the ones its extent's sum was taken over fails the call E_IO, and the
server names the block in the kernel log, while the rest of the disk,
the same file's other blocks too, still reads. Each test damages a disk
image as tests/test_files_supers.py does, and finds a file's blocks
through the host tool's stat."""

import re
from dataclasses import replace

import pytest

from tests.kernel import ROOT, TABLE_PAGES, assemble_file, bin_disk, run_image
from tests.test_files import (
    disk,
    disk_program,
    fs_more_pages,
    lseek,
    open_,
    read,
    report,
    run,
    said,
    string,
)
from tests.test_files_write import mkdir
from tools import fs
from tools.fs import PAGE, Filesystem

L = fs.L
E_IO, E_FAULT = L["E_IO"], L["E_FAULT"]
HELLO = "hello from a balanced-ternary machine"


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def console(shell, typed: str, on) -> str:
    """Everything the run printed, the kernel's log among it. Each test
    here took 4.0 to 4.8 million steps on one hart (2026-12-02)."""
    result = run_image(shell, input=typed, disk=on, max_steps=15_000_000)
    assert result.exit_code == 0, result.console
    return result.console


def damage(on, path: str, k: int, tryte: int = 5) -> int:
    """Change one tryte of file block k of path, its tryte'th, on the disk
    itself and not through the filesystem, so that the block no longer
    has the sum its extent records: that block's number."""
    data = Filesystem(on[0].read_bytes()).stat(path).data
    assert len(data) > k and data[k] != L["NO_BLOCK"], "precondition: block k is there"
    blocks = fs.read_blocks(on[0])
    at = L["BLOCK_T0"] + tryte
    old = blocks[data[k]].tryte(at)
    blocks[data[k]].set_tryte(at, old + 1 if old < fs.HALF else old - 1)
    fs.write_blocks(on[0], blocks)
    return data[k]


BAD_SUM = re.compile(r"fsd: bad sum in block (-?\d+)\n")


def bad_sums(out: str) -> list[int]:
    """The blocks the file server named in the kernel log."""
    return [int(n) for n in BAD_SUM.findall(out)]


def unlogged(out: str) -> str:
    """What was printed, without the file server's log lines, which may
    come between a command and what it said."""
    return BAD_SUM.sub("", out)


def numbers(result) -> list[int]:
    """The numbers a report program printed, the log's block numbers left
    out."""
    return said(replace(result, console=unlogged(result.console)))


def test_a_damaged_data_block_reads_as_an_error(shell):
    # Past INLINE_MAX, so that notes is in a data block, not its leaf.
    notes = "kept on a ternary disk\n" * 100
    on = bin_disk(etc_init="", notes=notes, other="fine\n")
    b = damage(on, "notes", 0)
    out = console(shell, "cat notes\ncat notes\ncat other\n", on)
    # Each time: the block is not taken as good after a failure.
    assert unlogged(out).count("$ cat notes\nsh: notes: error -14\n") == 2, out
    assert "kept on" not in out, out
    assert bad_sums(out) == [b, b], out
    assert "$ cat other\nfine\n" in out, out  # the disk still serves


def test_a_damaged_program_does_not_run(shell):
    # ssh-keygen, a program of several blocks, its second damaged, so the
    # first, with the magic word, is sound. (It was /bin/ls until ls
    # shrank to one block.) A bad option would print its usage at once.
    on = bin_disk(etc_init="")
    b = damage(on, "bin/ssh-keygen", 1)
    out = console(shell, "ssh-keygen -x\nhello\n", on)
    assert "$ ssh-keygen -x\nsh: cannot start it: -14\n" in unlogged(out), out
    assert "usage:" not in out, out  # it ran nothing
    assert bad_sums(out) == [b], out
    assert f"$ hello\n{HELLO}\n" in out, out  # other programs still run


def test_appending_to_a_block_keeps_what_was_there(shell):
    first = ("x" * 99 + "\n") * 25  # past INLINE_MAX, so in a block
    on = bin_disk(etc_init="", log=first)
    assert Filesystem.load(on[0]).stat("log").blocks == 1, "precondition"
    out = console(shell, "echo more >> log\ncat log\n", on)
    assert f"$ cat log\n{first}more\n" in out, out
    assert Filesystem.load(on[0]).read("log") == first + "more\n"
    assert bad_sums(out) == []


def test_overwriting_a_file_reads_back(shell):
    on = bin_disk(etc_init="")
    out = console(shell, "write f the first text\nwrite f second\ncat f\n", on)
    assert "$ cat f\nsecond\n" in out, out
    assert Filesystem.load(on[0]).read("f") == "second\n"  # checked as it loads


def test_the_rest_of_a_damaged_file_still_reads():
    text = "a" * PAGE + "b" * 10
    on = disk(f=text)
    b = damage(on, "f", 0)
    program = report(
        open_("p"),
        read(0, 5),  # block 0: damaged
        lseek(0, PAGE, "SEEK_SET"),
        read(0, 5),  # block 1: as it was written
        lseek(0, 0, "SEEK_SET"),
        read(0, 5),  # block 0 again: still damaged
        data=string("p", "f"),
    )
    result = run(program, disk=on)
    assert numbers(result) == [0, E_IO, PAGE, 5, 0, E_IO]
    assert bad_sums(result.console) == [b, b]


def write_from(fd: int, n: int, at: str) -> str:
    """write(fd, at, n), at an address rather than a label."""
    return f"""
        li    a0, SYS_WRITE
        li    a1, {fd}
        li    a2, {at}
        li    a3, {n}
        sys"""


def spawn_path(path: str) -> str:
    """The file server's spawn of the program whose path is at label path."""
    return f"""
        CALL_FS
        li    a2, FS_SPAWN
        la    a3, {path}
        li    a5, 0
        sys"""


SPAWN = spawn_path("p")

# A program longer than the server's windows, so that it loads in two
# lots: spawnas takes the first, loadw the second.
BIG_LONG = """
        la    a1, msg
        li    a0, SYS_PUTS
        sys
        li    a0, SYS_EXIT
        li    a1, 0
        sys
msg:    .string "the whole image\\n"
        .org  V_USER + 12 * PAGE
        .word 1
"""


def test_a_write_from_a_buffer_not_the_callers_changes_nothing():
    # Every way a write fills its trytes: a part of a block, from a copy
    # of the old block (a), a whole block, from nothing (b), and a part
    # of an inline file, in a fresh copy of its leaf (c). Each fails
    # E_FAULT, its block or leaf fresh and dirty in a window by then, and
    # the call's abort must drop it: the mkdir after commits, and would
    # write it. a and b are past INLINE_MAX, so in blocks.
    a, b, c = "kept in a\n" * 300, "kept in b\n" * 300, "kept in c\n" * 10
    on = disk(a=a, b=b, c=c)
    before = Filesystem.load(on[0])
    assert before.stat("a").blocks == before.stat("b").blocks == 1, "precondition"
    assert before.stat("c").blocks == 0, "precondition: c is inline"
    program = report(
        open_("pa", "O_WRONLY"),
        open_("pb", "O_WRONLY"),
        open_("pc", "O_WRONLY"),
        lseek(0, 5, "SEEK_SET"),
        write_from(0, 2, "V_USER + 9841"),  # its second tryte is past the page
        lseek(0, 0, "SEEK_CUR"),
        write_from(1, PAGE, "V_USER"),  # a whole block from the centre: half past
        lseek(1, 0, "SEEK_CUR"),
        lseek(2, 5, "SEEK_SET"),
        write_from(2, 2, "V_USER + 9841"),
        lseek(2, 0, "SEEK_CUR"),
        mkdir("d"),
        data=string("pa", "a")
        + string("pb", "b")
        + string("pc", "c")
        + string("d", "d"),
    )
    assert said(run(program, disk=on)) == [
        *(0, 1, 2),
        *(5, E_FAULT, 5),
        *(E_FAULT, 0),
        *(5, E_FAULT, 5),
        0,
    ]
    made = Filesystem.load(on[0])
    assert made.is_dir("d"), "precondition: the mkdir committed"
    for name, text in (("a", a), ("b", b), ("c", c)):
        assert made.read(name) == text
        was, now = before.stat(name), made.stat(name)
        assert (now.size, now.mtime, now.blocks) == (was.size, was.mtime, was.blocks)


def test_a_program_damaged_past_its_first_lot_does_not_run():
    # The second lot of a program longer than the server's windows: its
    # blocks are checked before loadw as the first lot's are before
    # spawnas. The child spawnas made never gets its whole image, and so
    # never runs.
    big = disk_program(BIG_LONG)
    assert (len(big) + PAGE - 1) // PAGE > L["NWIN"] + 1, "precondition: two lots"
    on = disk(48, dirs=("bin",), bin__big=big)
    b = damage(on, "bin/big", L["NWIN"] + 1)
    program = report(
        SPAWN,
        data=string("p", "/bin/big"),
    )
    result = run(
        program, disk=on, ram_pages=L["P_PROG0"] + 80 + fs_more_pages() + TABLE_PAGES
    )
    assert numbers(result) == [E_IO]
    assert "the whole image" not in result.console
    assert bad_sums(result.console) == [b]


def test_a_program_with_its_magic_damaged_fails_as_damaged():
    # Not as a file that is no program (E_NOEXEC): the first block, which
    # spawn reads the magic word and the size from, is checked before
    # either is believed.
    # Padded past INLINE_MAX, so that the program is in a data block.
    greet = disk_program("""
        li    a0, SYS_EXIT
        li    a1, 0
        sys
        .zero INLINE_MAX
""")
    on = disk(dirs=("bin",), bin__greet=greet)
    b = damage(on, "bin/greet", 0, tryte=0)  # the magic word's low tryte
    program = report(
        SPAWN,
        data=string("p", "/bin/greet"),
    )
    result = run(program, disk=on)
    assert numbers(result) == [E_IO]
    assert bad_sums(result.console) == [b]


def test_a_damaged_long_program_leaves_no_half_loaded_child():
    # Each failed spawn must give back what spawnas took: a child left
    # waiting for its image (ST_LOADING) keeps its slot and pages until
    # the file server ends, so repeated attempts run memory out and the
    # answer turns from E_IO into E_NOMEM.
    big = disk_program(BIG_LONG)
    on = disk(48, dirs=("bin",), bin__big=big)
    damage(on, "bin/big", L["NWIN"] + 1)
    tries = 10  # three leaked children already exhaust this run's pages
    program = report(*([SPAWN] * tries), data=string("p", "/bin/big"))
    result = run(
        program, disk=on, ram_pages=L["P_PROG0"] + 80 + fs_more_pages() + TABLE_PAGES
    )
    assert numbers(result) == [E_IO] * tries


def test_an_abandoned_spawn_leaves_the_caller_no_child_it_cannot_name():
    ok = disk_program("""
        li    a0, SYS_EXIT
        li    a1, 0
        sys
""")
    on = disk(48, dirs=("bin",), bin__big=disk_program(BIG_LONG), bin__ok=ok)
    damage(on, "bin/big", L["NWIN"] + 1)
    # Slots are handed out round robin (spawn.tst, free_slot), so the spawn
    # after a sound one's child takes the next slot: s1 + 1.
    program = report(
        spawn_path("pok") + "\n        mv    s1, a0",
        "        li    a0, SYS_WAIT\n        mv    a1, s1\n        sys",
        spawn_path("pbig"),
        "        li    a0, SYS_WAIT\n        addi  a1, s1, 1\n        sys",
        data=string("pok", "/bin/ok") + string("pbig", "/bin/big"),
    )
    result = run(
        program, disk=on, ram_pages=L["P_PROG0"] + 80 + fs_more_pages() + TABLE_PAGES
    )
    got = numbers(result)
    assert got[1:3] == [0, L["E_IO"]], got
    # The caller was answered E_IO, never the child's number: it must not
    # still be the caller's child (a zombie, which wait reports as 2).
    # E_NOCHILD is wait's name for E_NOPROC's value.
    assert got[3] == L["E_NOCHILD"], got
