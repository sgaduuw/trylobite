"""sbin/fsck checks the mounted filesystem from inside the machine, with
lib/rust/tryfs's checker, reading the disk itself through the disk
server while the file server keeps it."""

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


WORD_MAX = (3**27 - 1) // 2


def miscount_inodes(disk) -> None:
    """Make the superblock count one inode too many, with its sum made
    right again, so that the file server still mounts the disk (it does
    not count) but the checker sees the count is wrong."""
    path, _ = disk
    blocks = fs.read_blocks(path)
    sb = blocks[0]
    at = lambda i: fs.L["BLOCK_W0"] + 3 * i  # noqa: E731
    sb.set_word(at(fs.L["SB_INODES"]), sb.word(at(fs.L["SB_INODES"])) + 1)
    total = 0
    for i in range(fs.L["SB_WORDS"]):
        w = 0 if i == fs.L["SB_SUM"] else sb.word(at(i))
        total = total * fs.L["FS_SUM_RADIX"] + w  # tryfs's sum.rs
        if total > WORD_MAX:
            total -= 2 * WORD_MAX + 1
        elif total < -WORD_MAX:
            total += 2 * WORD_MAX + 1
    sb.set_word(at(fs.L["SB_SUM"]), total)
    fs.write_blocks(path, blocks)


def test_fsck_finds_a_sound_disk_sound(shell):
    out = said(
        shell,
        "write /notes hello\nmkdir /d\ncp /notes /d/x\nfsck\necho $?\nfsck -v\n",
        bin_disk(),
    )
    assert "$ fsck\n$ echo $?\n0\n" in out
    assert re.search(
        r"\$ fsck -v\n\d+ inodes, \d+ of 150 blocks in use, commit \d+\n", out
    ), out


def test_fsck_says_what_is_wrong_and_exits_with_4(shell):
    disk = bin_disk()
    miscount_inodes(disk)
    out = said(shell, "fsck\n", disk)
    assert re.search(
        r"\$ fsck\nthe superblock counts \d+ inodes, the tree holds \d+\n"
        r"sh: exit 4\n",
        out,
    ), out


def test_fsck_takes_only_v(shell):
    out = said(shell, "fsck -x\n", bin_disk())
    assert "$ fsck -x\nusage: fsck [-v]\nsh: exit 8\n" in out


def test_system_programs_are_in_sbin_and_found_by_path(shell):
    out = said(shell, "ls /sbin\necho $PATH\nifconfig\n/bin/ifconfig\n", bin_disk())
    for name in ("dhcp", "fsck", "httpd", "ifconfig", "ntpctl", "ntpd", "telnetd"):
        assert re.search(rf" {name}\n", out), out
    assert "$ echo $PATH\n/bin:/sbin\n" in out
    assert "$ ifconfig\ninet " in out
    assert "$ /bin/ifconfig\nsh: no such program: /bin/ifconfig\n" in out
