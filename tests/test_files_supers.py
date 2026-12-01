"""The file server writes the superblocks in turn and mounts from either
(docs/filesystem.md, lib/rust/tryfs fs.rs): each commit writes the block
the last one did not, so the one before stays whole, and a damaged newer
block 0 mounts from block 1 and is written again by the next commit."""

from tests.test_files import disk, report, run, said, string
from tests.test_files_write import call
from tools import fs
from tools.fs import Filesystem

L = fs.L


def test_the_server_writes_the_superblocks_in_turn():
    on = disk(f="x")
    before = [s["seq"] for s in Filesystem.load(on[0]).info()["supers"]]
    program = report(
        call("FS_MKDIR", "a"),
        call("FS_MKDIR", "b"),
        data=string("a", "a") + string("b", "b"),
    )
    assert said(run(program, disk=on)) == [0, 0]
    info = Filesystem.load(on[0]).info()
    assert [s["seq"] for s in info["supers"]] == [n + 2 for n in before]
    assert info["super"] == max(before) % 2


def test_the_server_mounts_from_block_1_and_heals_block_0():
    on = disk(f="x")
    blocks = fs.read_blocks(on[0])
    at = L["BLOCK_W0"] + 3 * L["SB_INODES"]
    blocks[0].set_word(at, blocks[0].word(at) + 1)  # block 0, the newer, damaged
    fs.write_blocks(on[0], blocks)
    program = report(call("FS_MKDIR", "d"), data=string("d", "d"))
    assert said(run(program, disk=on)) == [0]
    made = Filesystem.load(on[0])  # checked: both sound again
    assert made.info()["supers"][0]["state"] == "good"
    assert made.read("f") == "x" and made.is_dir("d")
