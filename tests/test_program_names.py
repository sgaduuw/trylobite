"""Where a program of the repository goes on the disk (#212): each has a
directory of its own, bin/NAME/ or sbin/NAME/, its main file and its
modules in it, and goes in /bin/NAME or /sbin/NAME, named after its
directory. The tests' own programs, tests/NAME.tst, keep their file's
name and go in /bin."""

from tests import kernel
from tools import fs
from tools.fs import Filesystem

SOURCE = """\
        .include "{layout}"
        .section disk, V_USER, V_USER
        .gp   USER_GP
        li    a0, SYS_EXIT
        li    a1, 0
        sys
"""


def test_a_program_is_named_after_its_directory(tmp_path):
    paths = ("bin/tiny/main.s", "sbin/daemon/main.s", "tests/own.s")
    for path in paths:
        (tmp_path / path).parent.mkdir(parents=True, exist_ok=True)
        (tmp_path / path).write_text(SOURCE.format(layout=fs.LAYOUT))
    made = Filesystem.new(150)
    put = [fs.put(made, tmp_path / path) for path in paths]
    assert put == ["/bin/tiny", "/sbin/daemon", "/bin/own"]
    assert [name for name, _ in made.listdir("/bin")] == ["own", "tiny"]
    assert [name for name, _ in made.listdir("/sbin")] == ["daemon"]


def test_every_program_directory_is_a_program_under_its_name():
    # A directory without a main file would go missing from the disk; a
    # program file left beside the directories is test_no_stray_programs'.
    dirs = sorted(
        f"{home}/{d.name}"
        for home in ("bin", "sbin")
        for d in (kernel.ROOT / home).iterdir()
        if d.is_dir()
    )
    assert sorted(kernel.disk_path(s) for s in kernel.bin_sources()) == dirs
