"""The file server's answers tell the truth: a call that reports an
error did not happen, and one that happened reports success. Most of
these run on a disk that refuses the server's writes: the device is
made smaller than the filesystem says (`--disk-blocks`), so every block
a commit writes past the blocks in use is not on the disk and the
commit fails, E_IO (detrytus docs/platform.md, Failure)."""

import pytest

from tests.test_descriptors import JOIN, TEXIT, stack, thread
from tests.test_files import (
    close,
    disk,
    lseek,
    open_,
    read,
    readdir,
    report,
    run,
    said,
    string,
)
from tests.test_files_write import C, T, W, after, write
from tools import fs
from tools.fs import Filesystem

L = fs.L


def refusing(**files: str):
    """A disk holding these files whose device ends past the last block
    in use and before the filesystem's last block. A commit copies at
    least one node, and new nodes go to the highest free block
    (`Fs::alloc_node`), past the device, so no commit lands."""
    path, blocks = disk(**files)
    info = Filesystem(path.read_bytes()).info()
    free, held = set(info["free"]), set(info["held"])
    end = 1 + max(set(range(blocks)) - (free - held))
    assert end < blocks, info  # precondition: a free block past the device
    return path, end


def test_a_refused_write_leaves_the_position():
    program = report(
        open_("p", "O_WRONLY"),
        write(0, 5),
        lseek(0, 0, "SEEK_CUR"),
        data=string("p", "/notes") + string("text", "hello"),
    )
    on = refusing(notes="")
    assert said(run(program, disk=on)) == [0, L["E_IO"], 0]
    assert Filesystem.load(on[0]).read("notes") == ""


def test_a_read_whose_access_time_is_refused_is_served():
    program = report(
        open_("p"),
        read(0, 5),
        lseek(0, 0, "SEEK_CUR"),
        read(0, 5),  # the next call mounts again, and reads on
        data=string("p", "/notes"),
    )
    on = refusing(notes="hello world")
    made = Filesystem.load(on[0])
    node = made.inode(made.lookup("notes"))

    def t(x):
        return (x.secs, x.nanos)

    assert t(node.atime) <= max(t(node.mtime), t(node.ctime))  # precondition: due
    out = run(program, disk=on)
    assert said(out) == [0, 5, 5, 5], out.console
    after = Filesystem.load(on[0])
    assert after.inode(after.lookup("notes")).atime == node.atime  # dropped


def test_a_readdir_that_cannot_copy_its_name_out_does_not_move_on():
    fault = """
        li    a0, SYS_IOCALL
        li    a1, 0
        li    a2, IO_READDIR
        li    a3, V_USER + 9841
        sys"""  # its name would end past the page: E_FAULT
    program = report(
        open_("d"),
        *[readdir(0)] * 3,  # ., .. and a
        fault,
        readdir(0),
        data=string("d", "/d"),
    )
    made = disk(dirs=("d",), d__a="", d__b="", d__c="")
    names = Filesystem.load(made[0])
    d, a, b = (names.lookup(p) for p in ("d", "d/a", "d/b"))
    assert said(run(program, disk=made)) == [0, d, L["ROOT_INO"], a, L["E_FAULT"], b]


# --- open hands over the descriptor last ---------------------------------------

# Copies of descriptor 0 in every other, 1 to NDESC - 1: leaves a0 = NDESC.
FILL_TABLE = """
        li    s1, 1
1:      li    a0, SYS_DUP2
        li    a1, 0
        mv    a2, s1
        sys
        addi  s1, s1, 1
        li    t0, NDESC
        blt   s1, t0, 1b
        mv    a0, s1"""


def test_an_open_with_no_descriptor_free_empties_nothing():
    # The server reserves the caller's descriptor before it changes
    # anything, so E_MFILE comes before O_TRUNC empties the file.
    program = report(
        open_("big"),
        FILL_TABLE,
        open_("big", W + T),
        close(1),
        open_("big"),
        read(1, 10),
        data=string("big", "big"),
    )
    on = disk(big="x" * 50)
    assert said(run(program, disk=on)) == [0, L["NDESC"], L["E_MFILE"], 0, 1, 10]
    assert after(on).read("big") == "x" * 50


def test_an_open_with_no_descriptor_free_makes_no_file():
    program = report(
        open_("old"),
        FILL_TABLE,
        open_("new", W + C),
        data=string("old", "old") + string("new", "new"),
    )
    on = disk(old="x")
    assert said(run(program, disk=on)) == [0, L["NDESC"], L["E_MFILE"]]
    assert after(on).lookup("new") is None


def test_a_refused_trunc_leaves_the_file_and_the_descriptor_free():
    # Nothing is handed over with the error, and the answer gives back
    # the descriptor reserved for the open.
    dup2 = """
        li    a0, SYS_DUP2
        li    a1, 0
        li    a2, 1
        sys"""
    program = report(
        open_("p"),
        open_("p", W + T),
        close(1),
        dup2,
        read(1, 10),
        data=string("p", "/big"),
    )
    on = refusing(big="x" * 50)
    assert said(run(program, disk=on)) == [0, L["E_IO"], L["E_BADF"], 1, 10]
    assert Filesystem.load(on[0]).read("big") == "x" * 50


RACE_ROUNDS = 12


@pytest.mark.parametrize("harts", [1, 3])
def test_an_open_racing_for_the_last_descriptor_fails_whole_or_succeeds(harts):
    # Init has one descriptor free, the last, which a thread of it takes
    # and gives back over and over while init opens big with O_TRUNC,
    # RACE_ROUNDS times. Each open has it, and may empty big, or fails
    # E_MFILE with big as it was. After each, init puts big back through
    # descriptor 0, so every round starts whole; s5 counts the E_MFILEs
    # that found big emptied.
    last = "NDESC - 1"
    side = f"""
f_side: li    a0, SYS_DUP2
        li    a1, 1
        li    a2, {last}
        sys
        mv    s1, a0
        li    a0, SYS_YIELD
        sys
        li    t0, {last}
        bne   s1, t0, 1f
        li    a0, SYS_CLOSE
        li    a1, {last}
        sys
1:      li    a0, SYS_YIELD
        sys
        lw    t0, f_stop
        beqz  t0, f_side
        {TEXIT}
        .align 1
f_stop: .word 0
{stack("f_stack")}"""
    fill = f"""
        li    s1, 2
1:      li    a0, SYS_DUP2
        li    a1, 1
        mv    a2, s1
        sys
        addi  s1, s1, 1
        li    t0, {last}
        blt   s1, t0, 1b
        mv    a0, s1"""
    rounds = f"""
        li    s3, 0                    # s3: opens that had it
        li    s4, 0                    # s4: E_MFILEs
        li    s5, 0                    # s5: E_MFILEs that found big emptied
        li    s6, 0                    # s6: any other answer
        li    s7, {RACE_ROUNDS}
f_loop: {open_("big", W + T)}
        bltz  a0, 1f
        addi  s3, s3, 1
        mv    a1, a0
        li    a0, SYS_CLOSE
        sys
        j     3f
1:      li    t0, E_MFILE
        beq   a0, t0, 2f
        mv    s6, a0
        j     3f
2:      addi  s4, s4, 1
        CALL_FS
        li    a2, FS_STAT
        la    a3, big
        la    a4, statbuf
        sys
        lw    t0, statbuf + ST_SIZE
        li    t1, 50
        beq   t0, t1, 3f
        addi  s5, s5, 1
3:      {lseek(0, 0, "SEEK_SET")}
        {write(0, 50)}
        addi  s7, s7, -1
        bnez  s7, f_loop
        mv    a0, s5"""
    program = report(
        open_("big", "O_WRONLY"),
        open_("other"),
        fill,
        thread("f_side", "f_stack"),
        rounds,
        "mv a0, s3",
        "mv a0, s4",
        "mv a0, s6",
        "li t0, 1\n        sw t0, f_stop\n        li a0, 0",
        JOIN,
        data=string("big", "big")
        + string("other", "other")
        + string("text", "y" * 50)
        + side,
    )
    on = disk(blocks=27, big="x" * 50, other="o")
    out = said(run(program, disk=on, harts=harts, max_steps=400_000_000))
    assert out[:4] == [0, 1, L["NDESC"] - 1, 0]
    assert out[4] == 0, out  # no E_MFILE emptied big
    assert out[5] + out[6] == RACE_ROUNDS and out[7] == 0, out
    assert out[8:] == [0, 0]  # the stop, the join
    assert after(on).read("big") == "y" * 50
