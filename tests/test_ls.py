"""bin/ls's listing against what the disk holds (tools/fs.py): the long
form's columns, dots, several paths, and what cannot be listed. Each test
passed on the Rust ls first
(docs/decisions/2026-12-23-programs-in-tryst-grep-sort-and-ls.md),
but for the one that says how
the two differ. It is named by its path, as
the shell has an ls of its own for what needs no option."""

import datetime
import stat

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk
from tests.test_tryst_programs import said, typed_long
from tools import fs

L = fs.L
MODES = [special * 0o1000 + x for special in range(8) for x in (0o000, 0o111)] + [
    0o754,
    0o421,
    0o124,
    0o4641,
    0o2416,
    0o1162,
]


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def output(shell, line: str, on) -> str:
    out = said(shell, line + "\n", on)
    assert out.startswith(f"$ {line}\n") and out.endswith("$ \n"), out
    return out[len(line) + 3 : -3]


def row(made, path: str, name: str) -> str:
    """The line `ls -l` has for the file at `path`, called `name`."""
    s = made.stat(path)
    is_dir = s.type == L["T_DIR"]
    mode = stat.filemode((stat.S_IFDIR if is_dir else stat.S_IFREG) + s.mode)
    when = datetime.datetime(1970, 1, 1) + datetime.timedelta(seconds=s.mtime.secs)
    return (
        f"{mode} {s.links:>2} {s.uid:>4} {s.gid:>4}{s.size:>8} "
        f"{when:%Y-%m-%d %H:%M} {name}{'/' if is_dir else ''}\n"
    )


def a_disk(on):
    """`on` with a directory d of files that differ in every column."""
    made = fs.Filesystem.load(on[0])
    made.mkdir("d")
    made.mkdir("d/sub")
    made.mkdir("d/.hid")
    made.write("d/.dot", "x" * 12)
    for i, mode in enumerate(MODES):
        name = f"d/m{i:02}"
        made.write(name, "y" * i)
        made.chmod(name, mode)
    made.chown("d/m01", 7, 12)
    made.chown("d/m02", 123456, 98765)  # wider than their columns
    made.utimes("d/m03", 5, -1)  # 1969
    made.utimes("d/m04", 5, 951_827_696)  # 2000-02-29
    made.utimes("d/m05", 5, 4_107_542_400)  # 2100-03-01
    made.save(on[0])
    return on


def names(made, path: str) -> list[str]:
    return [name for name, _ in made.listdir(path)]


def test_the_long_form_is_the_disks(shell):
    on = a_disk(bin_disk())
    out = output(shell, "/bin/ls -l d", on)
    made = fs.Filesystem.load(on[0])
    seen = [n for n in names(made, "d") if n[0] != "."]
    assert len(seen) == len(MODES) + 1  # and sub
    assert out == "".join(row(made, f"d/{n}", n) for n in seen)
    assert " 1969-12-31 23:59 m03\n" in out


@pytest.mark.parametrize("args", ["-la", "-al", "-l -a", "-a d -l"])
def test_a_shows_the_names_with_a_dot(shell, args):
    on = a_disk(bin_disk())
    line = f"/bin/ls {args}" + ("" if " d" in args else " d")
    out = output(shell, line, on)
    made = fs.Filesystem.load(on[0])
    want = row(made, "d", ".") + row(made, "/", "..")
    want += "".join(row(made, f"d/{n}", n) for n in names(made, "d"))
    assert out == want


def test_the_short_form_has_a_size_or_a_slash(shell):
    on = a_disk(bin_disk())
    made = fs.Filesystem.load(on[0])
    want = "".join(
        f"{n}/\n" if n in ("sub", ".hid") else f"{made.stat(f'd/{n}').size} {n}\n"
        for n in names(made, "d")
    )
    assert output(shell, "/bin/ls -a d", on) == "./\n../\n" + want
    short = "".join(w for w in want.splitlines(True) if "." not in w)
    assert output(shell, "/bin/ls d", on) == short
    assert output(shell, "/bin/ls d/", on) == short


def test_a_size_wider_than_its_column_pushes_the_rest(shell):
    on = bin_disk(programs=(ROOT / "tests" / "bighole.tst",))
    out = said(shell, "mkdir d\nbighole d/f\n/bin/ls -l d\n/bin/ls d\n", on)
    made = fs.Filesystem.load(on[0])
    assert made.stat("d/f").size == 123_456_789
    assert row(made, "d/f", "f") in out and "   0123456789 20" in out
    assert "\n123456789 f\n" in out


def test_each_directory_of_several_has_a_heading_and_a_complaint_its_place(shell):
    on = bin_disk(notes="four")
    typed = "mkdir d\ntouch d/f\nmkdir e\n/bin/ls d nope notes e\n"
    assert said(shell, typed, on).endswith(
        "$ /bin/ls d nope notes e\nd:\n0 f\nls: nope: no such file or directory\n"
        "4 notes\ne:\nsh: exit 1\n$ \n"
    )


def test_a_file_is_listed_as_it_was_named(shell):
    on = bin_disk(notes="four")
    out = output(shell, "/bin/ls -l /bin/../bin/hello notes", on)
    made = fs.Filesystem.load(on[0])
    want = row(made, "bin/hello", "/bin/../bin/hello") + row(made, "notes", "notes")
    assert out == want


def test_a_dash_alone_is_a_path_and_an_empty_one_is_no_file(shell):
    on = bin_disk()
    typed = "/bin/ls -\ntouch ./-\n/bin/ls - -a\n/bin/ls ''\n"
    why = "no such file or directory\nsh: exit 1\n"
    assert said(shell, typed, on) == (
        f"$ /bin/ls -\nls: -: {why}$ touch ./-\n$ /bin/ls - -a\n0 -\n"
        f"$ /bin/ls ''\nls: : {why}$ \n"
    )


@pytest.mark.parametrize("args", ["-x", "-lx d", "--", "-l --"])
def test_what_is_no_option_is_refused(shell, args):
    usage = "usage: ls [-l] [-a] [PATH...]\nsh: exit 2\n"
    assert output(shell, f"/bin/ls {args}", bin_disk()) == usage


def test_a_directory_it_may_not_read_is_said(shell):
    on = bin_disk(programs=(ROOT / "tests" / "asuser.tst",))
    said(shell, "mkdir d\ntouch d/f\nchmod 711 d\n", on)
    out = said(shell, "asuser 7 7 /bin/ls d .\n", on)
    assert "ls: d: permission denied\n" in out and "sh: exit 1\n" in out


def test_entries_it_may_not_look_up_are_said_and_the_rest_goes_on(shell):
    # Read but not search: the names are there and nothing of the files.
    on = bin_disk(programs=(ROOT / "tests" / "asuser.tst",))
    said(shell, "mkdir d\ntouch d/f\nchmod 744 d\nmkdir e\n", on)
    out = said(shell, "asuser 7 7 /bin/ls -a d e\n", on)
    assert out == (
        "$ asuser 7 7 /bin/ls -a d e\nd:\nls: d: permission denied\n"
        "e:\n./\n../\nsh: exit 1\n$ \n"
    )


def test_a_directory_with_no_dots_to_look_up_is_no_failure(shell):
    # /dev is the device server's, which has neither.
    on = bin_disk(etc_init="device null /sbin/nulld\n")
    assert output(shell, "/bin/ls -a /dev", on) == "0 null\n"


def test_it_lists_an_entry_whose_path_just_fits_after_a_slash(shell):
    # DIR/ and the name are PATH_MAX together: one more / is one too many.
    part = "n" * L["NAME_MAX"]
    on = bin_disk()
    made = fs.Filesystem.load(on[0])
    made.mkdir(part)
    made.mkdir(f"{part}/{part}")
    made.mkdir(f"{part}/{part}/{part}")
    made.mkdir(f"{part}/{part}/{part}/aa")
    made.save(on[0])
    path = f"{part}/{part}/{part}/aa/"
    name = "f" * (L["PATH_MAX"] - len(path))
    assert 0 < len(name) <= L["NAME_MAX"]
    typed = typed_long("N", path) + f"touch ${{N}}{name}\n/bin/ls $N > out 2> err\n"
    said(shell, typed, on)
    made = fs.Filesystem.load(on[0])
    assert (made.read("out"), made.read("err")) == (f"0 {name}\n", "")


def test_a_hidden_entry_is_no_complaint_without_a(shell):
    # Read but not search, and only a hidden name. (The Rust ls looked it up
    # before it left it out, and complained.)
    on = bin_disk(programs=(ROOT / "tests" / "asuser.tst",))
    said(shell, "mkdir d\ntouch d/.f\nchmod 744 d\n", on)
    line = "asuser 7 7 /bin/ls d"
    assert said(shell, f"{line}\n", on) == f"$ {line}\n$ \n"
