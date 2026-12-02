"""The file server's answers tell the truth: a call that reports an
error did not happen, and one that happened reports success. Most of
these run on a disk that refuses the server's writes: the device is
made smaller than the filesystem says (`--disk-blocks`), so every block
a commit writes past the blocks in use is not on the disk and the
commit fails, E_IO (detrytus docs/platform.md, Failure)."""

from tests.test_files import (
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
from tests.test_files_write import write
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
