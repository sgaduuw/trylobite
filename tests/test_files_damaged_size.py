"""A file whose size the disk holds wrongly, with every sum sound (#222).

Sums catch damage to what was written, not a wrong value written with a
sound sum; a size is such a value. The file server's arithmetic on it is
a word's, which wraps where an i64's did not, so each call that does
arithmetic on a size must stop before a wrap, and give no trytes past
the file's own. The host tool's `size` command writes such a size."""

from tests.test_files import L, disk, lseek, open_, read, report, run, said, string
from tools.fs import Filesystem

WORD_MIN = -(3**27 - 1) // 2  # Word::MIN, -3,812,798,742,493
WORD_MAX = -WORD_MIN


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
