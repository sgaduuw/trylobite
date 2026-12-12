"""Counts the disk holds wrongly, with every sum sound (#222).

Sums catch damage to what was written, not a wrong value written with a
sound sum; a file's size, an extent's length and the superblock's inode
count are such values. The file server's arithmetic on them is a
word's, which wraps where an i64's did not, so each call that does
arithmetic on one must stop before a wrap, and give no trytes past the
file's own. The host tool's `size` command writes a damaged size."""

from tests.test_files import (
    L,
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
from tools import fs
from tools.fs import Filesystem

WORD_MIN = -(3**27 - 1) // 2  # Word::MIN, -3,812,798,742,493
WORD_MAX = -WORD_MIN
PAGE = L["PAGE"]


def damaged(size: int, **files: str):
    """A disk of these files, a's size made `size`."""
    on = disk(**files)
    made = Filesystem.load(on[0])
    made.set_size("/a", size)
    made.save(on[0])
    return on


def test_a_read_past_a_damaged_negative_size_reads_nothing():
    # a and b are both inline in one leaf. Every position is past a size
    # of Word::MIN, so a read from position 1 must answer 0 and copy
    # nothing: read_at trusts its caller to stop at the size
    # (crates/tryfs/src/inline.rs), and past a's value lies the rest of
    # the leaf, b's text among it. (Granny's review of #222 found it.)
    on = damaged(WORD_MIN, a="ab", b="b's text, which a's reader must never see\n")
    program = report(
        open_("p"),
        lseek(0, 1, "SEEK_SET"),
        read(0, 100),
        data=string("p", "a"),
    )
    assert said(run(program, disk=on)) == [0, 1, 0]


def less_max(step: str) -> str:
    """step, its answer less Word::MAX: putn prints 11 digits at most."""
    return f"{step}\n        li    t0, {WORD_MAX}\n        sub   a0, a0, t0"


def test_a_seek_from_a_damaged_negative_end_stays_in_words():
    # From an end of Word::MIN, Word::MAX on is position 0, and anything
    # short of it is before the start: E_INVAL, as with a sound size.
    # The bound on the offset, Word::MAX less the end, is past a word
    # for a negative end, and must not wrap.
    on = damaged(WORD_MIN, a="ab")
    program = report(
        open_("p"),
        lseek(0, WORD_MAX, "SEEK_END"),
        lseek(0, 0, "SEEK_END"),
        lseek(0, WORD_MAX - 1, "SEEK_END"),
        data=string("p", "a"),
    )
    assert said(run(program, disk=on)) == [0, 0, L["E_INVAL"], L["E_INVAL"]]


def test_a_listing_at_the_largest_position_goes_no_further():
    # A position past Word::MAX is no word: a listing there is E_INVAL,
    # and changes nothing, so the listing goes on from the start.
    program = report(
        open_("r"),
        less_max(lseek(0, WORD_MAX, "SEEK_SET")),
        readdir(0),
        less_max(lseek(0, 0, "SEEK_CUR")),
        lseek(0, 0, "SEEK_SET"),
        readdir(0),
        data=string("r", "/"),
    )
    assert said(run(program, disk=disk(a="ab"))) == [
        0,
        0,
        L["E_INVAL"],
        0,
        0,
        L["ROOT_INO"],
    ]


def test_a_program_whose_damaged_size_nears_a_words_end_is_refused():
    # A program in a block, its size Word::MAX and its header's EXEC_SIZE
    # all but EXEC_HEAD of it: it passes the header's check, and the
    # count of blocks to hand over must not wrap on the way to a lot of
    # them. Its first lot has no second block: E_NOEXEC, and the file
    # server goes on (the open after it). (Granny's review of #222.)
    head = fs.split_word(L["EXEC_MAGIC"]) + fs.split_word(WORD_MAX - L["EXEC_HEAD"])
    on = disk(16, prog=head + [0] * (PAGE - len(head)), other="x")
    made = Filesystem.load(on[0])
    made.chmod("prog", L["MODE_PROGRAM"])
    made.set_size("/prog", WORD_MAX)
    made.save(on[0])
    spawn = """
        CALL_FS
        li    a2, FS_SPAWN
        la    a3, p
        li    a5, 0
        sys"""
    program = report(spawn, open_("o"), data=string("p", "prog") + string("o", "other"))
    assert said(run(program, disk=on)) == [L["E_NOEXEC"], 0]


def test_statfs_saturates_a_damaged_inode_count():
    # No mount checks the superblock's inode count: Word::MAX there, with
    # the sums sound, must not wrap when the free inodes are added to it.
    # (Granny's review of #222.)
    on = disk(a="ab")
    blocks = fs.read_blocks(on[0])
    for b in range(L["FS_SUPERS"]):
        blocks[b].set_word(L["BLOCK_W0"] + 3 * L["SB_INODES"], WORD_MAX)
        blocks[b].set_word(
            L["BLOCK_W0"] + 3 * L["SB_SUM"], fs.superblock_sum(blocks[b])
        )
    fs.write_blocks(on[0], blocks)
    statfs = """
        CALL_FS
        li    a2, FS_STATFS
        la    a3, statbuf
        sys"""
    count = f"""
        lw    a0, statbuf + SF_INODES
        li    t0, {WORD_MAX}
        sub   a0, a0, t0"""
    program = report(statfs, count)
    assert said(run(program, disk=on)) == [0, 0]


def test_an_extent_past_the_disk_is_refused_before_stat_counts_it():
    # stat's block count sums a file's extent lengths, and stops at the
    # disk's blocks (Server::blocks_of). A length of 17 is past EXT_MAX
    # and does not match the extent's shape, so the mount refuses it as
    # malformed before stat runs, and stat answers the mount's E_IO. This
    # pins that refusal only: it does not reach the mount's on-the-disk or
    # used-twice checks, nor blocks_of's own bound.
    on = disk(16, f="x" * (PAGE + 5))
    made = Filesystem.load(on[0])
    made.set_extent_len("/f", 17)
    made.save(on[0])
    stat = """
        CALL_FS
        li    a2, FS_STAT
        la    a3, p
        la    a4, statbuf
        sys"""
    assert said(run(report(stat, data=string("p", "f")), disk=on)) == [L["E_IO"]]
