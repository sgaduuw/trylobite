"""The shell's file built-ins, ls, cat, write, rm, mkdir and rmdir, on the
filesystem of docs/filesystem.md, through the file server. tools/fs.py makes
the disks."""

import pytest

from tests.kernel import ROOT, assemble_file, new_disk, run_image, shell_filesystem
from tools.fs import PAGE, Filesystem

# The blocks /bin/sh takes, with /bin, on every disk here: the shell is
# on the disk, and ls lists its directory first.
_, SH_BLOCKS = shell_filesystem(20)


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def disk(blocks: int = 8, dirs: tuple[str, ...] = (), **files: str):
    """A new disk holding a filesystem with the shell, /bin/sh, and these
    directories and text files: (path, blocks). blocks is the
    filesystem's size less the shell's blocks, so that the blocks a test
    makes are numbered from 2 + SH_BLOCKS, after the two superblocks and
    the shell's. A file's name may hold slashes, as __ ."""
    path = new_disk()
    made, _ = shell_filesystem(blocks + SH_BLOCKS)
    for name in dirs:
        made.mkdir(name)
    for name, text in files.items():
        made.write(name.replace("__", "/"), text)
    made.save(path)
    return path, blocks + SH_BLOCKS


def said(shell, typed: str, on) -> str:
    """What the shell printed between booting and its exit."""
    result = run_image(shell, input=typed, disk=on, max_steps=15_000_000)
    assert result.exit_code == 0, result.console
    console = result.after_boot
    return console.split("trylobite: process 7 exited")[0]  # the shell


def test_ls_lists_each_file_with_its_size(shell):
    on = disk(notes="kept on a ternary disk\n", empty="")
    # In name order: a directory's entries are sorted in the tree.
    assert said(shell, "ls\n", on) == "$ ls\nbin/\ndev/\n0 empty\n23 notes\n$ \n"


def test_ls_marks_directories_and_lists_them(shell):
    on = disk(dirs=("docs", "docs/old"), docs__a="one\n", top="x")
    assert said(shell, "ls\nls docs\nls /docs/old/\n", on) == (
        "$ ls\nbin/\ndev/\ndocs/\n1 top\n$ ls docs\n4 a\nold/\n$ ls /docs/old/\n$ \n"
    )


def test_ls_hides_names_that_start_with_a_dot(shell):
    on = disk(**{".profile": "hidden\n", "shown": ""})
    assert said(shell, "ls\n", on) == "$ ls\nbin/\ndev/\n0 shown\n$ \n"


def test_cat_prints_a_file(shell):
    on = disk(notes="line one\nline two\n", empty="")
    assert said(shell, "cat notes\ncat empty\n", on) == (
        "$ cat notes\nline one\nline two\n$ cat empty\n$ \n"
    )


def test_cat_follows_a_path(shell):
    on = disk(dirs=("a", "a/b"), a__b__c="deep down\n")
    assert said(shell, "cat a/b/c\ncat //a//b/../b/./c\n", on) == (
        "$ cat a/b/c\ndeep down\n$ cat //a//b/../b/./c\ndeep down\n$ \n"
    )


def test_cat_reads_a_file_over_several_blocks(shell):
    text = "".join(chr(ord("a") + i % 26) for i in range(2 * PAGE + 5)) + "\n"
    # Eight: two superblocks, the leaf and big's three blocks leave two
    # (the host tool frees the leaf the write copied). The first read of
    # a file just written stamps its access time (relatime), a commit
    # that copies the leaf and holds the old one until the next: starting
    # /bin/sh takes one, and cat's read of big the other, which frees the
    # first.
    on = disk(8, big=text)
    assert said(shell, "cat big\n", on) == f"$ cat big\n{text}$ \n"


def test_failures_are_said_and_the_shell_goes_on(shell):
    on = disk(dirs=("d",), f="text\n")
    out = said(shell, "cat nope\ncat d\nls f\ncat f/x\nls nope\nrm\n", on)
    assert out == (
        "$ cat nope\nsh: nope: no such file or directory\n"
        "$ cat d\nsh: d: is a directory\n"
        "$ ls f\nsh: f: not a directory\n"
        "$ cat f/x\nsh: f/x: not a directory\n"
        "$ ls nope\nsh: nope: no such file or directory\n"
        "$ rm\nsh: which file?\n$ \n"
    )


def test_a_long_name_is_a_name(shell):
    # Names have up to NAME_MAX (60) code points, more than the shell's
    # line holds after "cat "; tests/test_files.py has the server refuse
    # a longer one.
    long = "y" * 56
    on = disk(**{long: "ok\n"})
    assert said(shell, f"cat {long}\n", on) == f"$ cat {long}\nok\n$ \n"


def test_the_shell_does_not_run_out_of_descriptors(shell):
    # Each built-in closes what it opened, failing or not: more than NDESC (9)
    # of them still work.
    on = disk(dirs=("d",), f="x\n")
    out = said(shell, "cat f\nls f\n" * 6 + "cat f\n", on)
    assert out.count("$ cat f\nx\n") == 7


def test_without_a_filesystem_there_is_no_shell(shell):
    # The shell is a file: on a blank disk, or with none, init says it
    # cannot start it and gives up (INIT_LOST).
    for blank in ((new_disk(), 3), None):
        result = run_image(shell, input="ls\n", disk=blank)
        assert result.after_boot == (
            "init: cannot start /bin/sh\n"
            "trylobite: process 0 exited with code 1\n"
            f"trylobite: all processes exited after {result.ticks()} timer interrupts\n"
        )


def test_write_makes_a_file_the_tool_can_read(shell):
    on = disk()
    out = said(shell, "write motd  welcome to   ternary\ncat motd\n", on)
    assert out == (
        "$ write motd  welcome to   ternary\n$ cat motd\nwelcome to   ternary\n$ \n"
    )
    assert Filesystem.load(on[0]).read("motd") == "welcome to   ternary\n"


def test_write_replaces_a_file_and_frees_what_it_held(shell):
    on = disk(motd="x" * (2 * PAGE))
    said(shell, "write motd new text\n", on)
    made = Filesystem.load(on[0])
    assert made.read("motd") == "new text\n"
    # Blocks 0 and 1 and the tree's leaf, which holds the new text inline:
    # free counts held blocks, which only the older superblock's tree
    # still needs.
    assert len(made.free_blocks()) == 8 - 3


def test_mkdir_rm_and_rmdir(shell):
    on = disk()
    out = said(
        shell,
        "mkdir docs\nwrite docs/a one\nmkdir docs\nrmdir docs\nrm docs\n"
        "ls docs\nrm docs/a\nrmdir docs\nls\nrm nope\n",
        on,
    )
    assert out == (
        "$ mkdir docs\n$ write docs/a one\n"
        "$ mkdir docs\nsh: docs: file exists\n"
        "$ rmdir docs\nsh: docs: directory not empty\n"
        "$ rm docs\nsh: docs: is a directory\n"
        "$ ls docs\n4 a\n$ rm docs/a\n$ rmdir docs\n$ ls\nbin/\ndev/\n"
        "$ rm nope\nsh: nope: no such file or directory\n$ \n"
    )
    made = Filesystem.load(on[0])
    assert [name for name, _ in made.listdir()] == ["bin", "dev"]
    # All but blocks 0 and 1, the shell's and the tree's one leaf (held
    # blocks count as free): the leaf is one from the end, where the
    # commit that made /dev at boot (init taking the devices descriptor)
    # left the tree's blocks turning over.
    free = list(range(2 + SH_BLOCKS, 8 + SH_BLOCKS))
    del free[-2]
    assert made.free_blocks() == free


def test_a_full_disk_is_said(shell):
    # Five: two superblocks and the leaf, which holds a inline, leave two.
    # Starting /bin/sh stamps its access time (relatime: its first read
    # since it was written), a commit that copies the leaf into one and
    # holds the old leaf, so one is free. b, of 2,561 trytes, is past
    # INLINE_MAX (a write of the line's length would be kept inline and
    # fit), so it needs that one for its data and another for the leaf's
    # new copy, but a directory takes no block of its own: mkdir copies
    # the leaf into it, and its commit frees the held one, which cat's
    # first read of a then copies the leaf into.
    on = disk(5, a="first\n")
    grow = "x=0123456789\n" + "x=$x$x\n" * 8  # 2,560 characters
    out = said(shell, grow + "write b $x\nmkdir d\ncat a\n", on)
    assert out.endswith(
        "$ write b $x\nsh: b: no space left\n$ mkdir d\n$ cat a\nfirst\n$ \n"
    )


def test_cd_pwd_and_relative_paths(shell):
    on = disk(dirs=("docs",), docs__a="in docs\n", top="at the top\n")
    out = said(
        shell,
        "pwd\ncd docs\npwd\nls\ncat a\ncat ../top\nmkdir sub\ncd sub\npwd\n"
        "rmdir /docs/sub\ncd nope\ncd /docs/a\ncd\npwd\nls docs\n",
        on,
    )
    assert out == (
        "$ pwd\n/\n$ cd docs\n$ pwd\n/docs\n$ ls\n8 a\n$ cat a\nin docs\n"
        "$ cat ../top\nat the top\n$ mkdir sub\n$ cd sub\n$ pwd\n/docs/sub\n"
        "$ rmdir /docs/sub\nsh: /docs/sub: busy\n"
        "$ cd nope\nsh: nope: no such file or directory\n"
        "$ cd /docs/a\nsh: /docs/a: not a directory\n"
        "$ cd\n$ pwd\n/\n$ ls docs\n8 a\nsub/\n$ \n"
    )
