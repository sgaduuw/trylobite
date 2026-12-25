"""sbin/fsck checks the mounted filesystem from inside the machine, with
tryst/tryfs's checker, reading the disk's blocks as they are through
the file server (FS_BLOCK), which alone holds the disk, while it keeps
working."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tools import fs


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def said(shell, typed: str, disk) -> str:
    """What the shell and its programs printed after the boot, without
    the kernel's lines."""
    result = run_image(shell, input=typed, disk=disk, max_steps=40_000_000)
    assert result.exit_code == 0, result.console
    return re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)


def miscount_inodes(disk) -> None:
    """Make the superblock a mount takes count one inode too many, with
    its sum made right again, so that the file server still mounts the
    disk from it (it does not count) but the checker sees the count is
    wrong."""
    path, _ = disk
    blocks = fs.read_blocks(path)
    sb = blocks[fs.Filesystem(path.read_bytes()).info()["super"]]
    at = fs.L["BLOCK_W0"] + 3 * fs.L["SB_INODES"]
    sb.set_word(at, sb.word(at) + 1)
    sb.set_word(fs.L["BLOCK_W0"] + 3 * fs.L["SB_SUM"], fs.superblock_sum(sb))
    fs.write_blocks(path, blocks)


def add_record(disk, key: list[int], value: list[int]) -> None:
    """Put a record after all others, with every sum above it made right
    again: only the checker can see what is wrong with it."""
    path, _ = disk
    layout = fs.L
    blocks = fs.read_blocks(path)

    def get(b: int, i: int) -> int:
        return blocks[b].word(layout["BLOCK_W0"] + 3 * i)

    def put(b: int, i: int, value: int) -> None:
        blocks[b].set_word(layout["BLOCK_W0"] + 3 * i, value)

    def add(b: int) -> int:
        """Into the tree at block b, by its last children: b's new sum."""
        last = end = layout["N_ITEMS"]
        for _ in range(get(b, layout["N_COUNT"])):
            last, end = end, end + layout["IT_KEY"] + get(b, end) + get(b, end + 1)
        if get(b, layout["N_LEVEL"]) == 0:
            for word in (len(key), len(value), *key, *value):
                put(b, end, word)
                end += 1
            put(b, layout["N_COUNT"], get(b, layout["N_COUNT"]) + 1)
            put(b, layout["N_USED"], end - layout["N_ITEMS"])
        else:
            child = last + layout["IT_KEY"] + get(b, last)
            put(b, child + layout["CH_SUM"], add(get(b, child + layout["CH_BLOCK"])))
        put(b, layout["N_SUM"], fs.block_sum(blocks[b], end, layout["N_SUM"]))
        return get(b, layout["N_SUM"])

    sb = fs.Filesystem(path.read_bytes()).info()["super"]
    put(sb, layout["SB_TABLE"] + layout["RT_SUM"], add(get(sb, layout["SB_ROOT"])))
    put(sb, layout["SB_SUM"], fs.superblock_sum(blocks[sb]))
    fs.write_blocks(path, blocks)


def test_fsck_finds_a_sound_disk_sound(shell):
    out = said(
        shell,
        "write /notes hello\nmkdir /d\ncp /notes /d/x\nfsck\necho $?\nfsck -v\n",
        bin_disk(),
    )
    assert "$ fsck\n$ echo $?\n0\n" in out
    m = re.search(
        r"\$ fsck -v\n(\d+) inodes, (\d+) of 150 blocks in use, commit (\d+)\n", out
    )
    assert m, out
    inodes, used, commit = map(int, m.groups())
    # The four written above at least, some blocks but not all, a commit.
    assert inodes >= 4 and 0 < used < 150 and commit > 0, out


def test_fsck_says_what_is_wrong_and_exits_with_4(shell):
    disk = bin_disk()
    miscount_inodes(disk)
    out = said(shell, "fsck\n", disk)
    assert re.search(
        r"\$ fsck\nthe superblock counts \d+ inodes, the tree holds \d+\n"
        r"sh: exit 4\n",
        out,
    ), out


def test_fsck_reports_a_record_with_too_short_a_key(shell):
    disk = bin_disk()
    add_record(disk, [99999], [1, 1])
    problem = "inode 99999: a record of kind 0 that makes no sense"
    with pytest.raises(fs.FsError, match=problem):
        fs.Filesystem(disk[0].read_bytes()).check()
    assert f"$ fsck\n{problem}\nsh: exit 4\n" in said(shell, "fsck\n", disk)


def test_a_disk_that_keeps_changing_is_not_judged(shell):
    disk = bin_disk(loop="while true; do echo x > /f; done\n")
    out = said(shell, "sh /loop &\nfsck\nkill %1\nfsck\necho $?\n", disk)
    assert (
        "$ fsck\nfsck: the disk kept changing while it was checked; try again\n"
        "sh: exit 8\n" in out
    ), out
    assert out.endswith("$ fsck\n$ echo $?\n0\n$ \n"), out


def test_fsck_takes_only_v(shell):
    out = said(shell, "fsck -x\n", bin_disk())
    assert "$ fsck -x\nusage: fsck [-v]\nsh: exit 8\n" in out


def test_system_programs_are_in_sbin_and_found_by_path(shell):
    out = said(shell, "ls /sbin\necho $PATH\nifconfig\n/bin/ifconfig\n", bin_disk())
    for name in ("dhcp", "fsck", "httpd", "ifconfig", "ntpctl", "ntpd"):
        assert re.search(rf" {name}\n", out), out
    assert "$ echo $PATH\n/bin:/sbin\n" in out
    assert "$ ifconfig\ninet " in out
    assert "$ /bin/ifconfig\nsh: no such program: /bin/ifconfig\n" in out


def test_only_root_may_check_the_disk(shell):
    # Only the file server holds the disk's descriptor (#275), so fsck
    # reads through the file server's FS_BLOCK, which serves root alone:
    # an ordinary user would otherwise read every file, whatever its mode.
    from tests.test_login import console

    out = console(shell, "su -c fsck ada\nfsck\necho $?\n", etc_init="")
    assert "$ su -c fsck ada\nfsck: only root may read the disk\n" in out, out
    assert "$ fsck\n$ echo $?\n0\n" in out, out
