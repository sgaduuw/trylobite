"""The everyday file programs of bin/: cp, mv, head, grep and touch. Each
takes its operands as arguments, and head and grep read standard input
when no file is named, so they work in pipes and with redirection. mv is
the file server's rename (tests/test_files_rename.py)."""

import datetime
import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tests.test_tryst_programs import typed_long
from tools.fs import PAGE, Filesystem, L

EPOCH = datetime.datetime(1970, 1, 1)

NOTES = "one apple\ntwo pear\nthree apple pie\nfour\n"


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def said(shell, typed: str, on=None, max_steps: int = 25_000_000) -> str:
    """What the shell printed between booting and its exit, without the
    kernel's lines."""
    result = run_image(
        shell, input=typed, disk=on or bin_disk(notes=NOTES), max_steps=max_steps
    )
    assert result.exit_code == 0, result.console
    return re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)


def test_touch_makes_empty_files_and_leaves_others_alone(shell):
    on = bin_disk(notes=NOTES)
    assert said(shell, "touch a b notes\nls\ntouch\n", on) == (
        "$ touch a b notes\n$ ls\n0 a\n0 b\nbin/\ndev/\n40 notes\nsbin/\n"
        "$ touch\nusage: touch FILE...\nsh: exit 1\n$ \n"
    )
    assert said(shell, "touch no/a bin\n", on) == (
        "$ touch no/a bin\ntouch: no/a: no such file or directory\nsh: exit 1\n$ \n"
    )
    Filesystem.load(on[0])  # whole


def test_head_says_the_first_lines_of_files_or_its_input(shell):
    ten = "".join(f"{n}\n" for n in range(1, 13))
    on = bin_disk(notes=NOTES, ten=ten)
    assert said(shell, "head ten\nhead -n 2 notes\nhead -n 0 notes\n", on) == (
        "$ head ten\n" + "".join(f"{n}\n" for n in range(1, 11)) + "$ head -n 2 notes\n"
        "one apple\ntwo pear\n$ head -n 0 notes\n$ \n"
    )
    assert said(shell, "ls bin | head -n 2\nhead -n 1 < notes\n", on) == (
        "$ ls bin | head -n 2\n"
        f"{_size('chmod')} chmod\n{_size('chown')} chown\n"
        "$ head -n 1 < notes\none apple\n$ \n"
    )


def _size(name: str) -> int:
    on = bin_disk()
    made = Filesystem.load(on[0])
    return made.inode(made.lookup(f"bin/{name}")).size


def test_head_heads_each_file_by_name_when_there_are_several(shell):
    assert said(shell, "head -n 1 notes nope notes\n") == (
        "$ head -n 1 notes nope notes\n==> notes <==\none apple\n"
        "head: nope: no such file or directory\n"
        "\n==> notes <==\none apple\nsh: exit 1\n$ \n"
    )
    assert said(shell, "head -n x notes\nhead -c 1\n") == (
        "$ head -n x notes\nusage: head [-n N] [FILE]...\nsh: exit 1\n"
        "$ head -c 1\nusage: head [-n N] [FILE]...\nsh: exit 1\n$ \n"
    )


def test_grep_says_the_lines_holding_the_text(shell):
    assert said(shell, "grep apple notes\ngrep -v apple notes\ngrep e notes\n") == (
        "$ grep apple notes\none apple\nthree apple pie\n"
        "$ grep -v apple notes\ntwo pear\nfour\n"
        "$ grep e notes\none apple\ntwo pear\nthree apple pie\n$ \n"
    )


def test_grep_reads_its_input_and_exits_one_when_nothing_matched(shell):
    assert said(shell, "cat notes | grep pie\ngrep kiwi < notes\n") == (
        "$ cat notes | grep pie\nthree apple pie\n$ grep kiwi < notes\nsh: exit 1\n$ \n"
    )


def test_grep_names_the_file_of_each_line_when_there_are_several(shell):
    on = bin_disk(notes=NOTES, more="pie crust\nno newline at the end pie")
    assert said(shell, "grep pie notes more nope\n", on) == (
        "$ grep pie notes more nope\nnotes:three apple pie\nmore:pie crust\n"
        "more:no newline at the end pie\n"
        "grep: nope: no such file or directory\nsh: exit 2\n$ \n"
    )
    assert said(shell, "grep\ngrep -x a\n", on) == (
        "$ grep\nusage: grep [-v] TEXT [FILE]...\nsh: exit 2\n"
        "$ grep -x a\nusage: grep [-v] TEXT [FILE]...\nsh: exit 2\n$ \n"
    )


def test_cp_copies_a_file_and_into_a_directory(shell):
    big = "".join(chr(ord("a") + n % 26) for n in range(PAGE + 100))
    on = bin_disk(126, notes=NOTES, big=big)
    typed = "cp notes copy\nmkdir d\ncp notes big d\ncp notes copy\nls d\n"
    # 10,403,075 steps at 1 hart (10,140,987 at 3), detrytus --stats,
    # 2026-12-02, with io::copy writing 6,561-tryte chunks; 28,016,930
    # at 8803633, with 256-tryte ones, the figure docs/filesystem.md and
    # docs/decisions/2026-12-02-io-copy-writes-a-third-of-a-block-at-a-time.md
    # give. Each write copies its block on write and sums it
    # whole, so the count of writes is most of the cost. About a tenth
    # to spare.
    assert said(shell, typed, on, max_steps=11_500_000) == (
        f"$ cp notes copy\n$ mkdir d\n$ cp notes big d\n$ cp notes copy\n"
        f"$ ls d\n{len(big)} big\n40 notes\n$ \n"
    )
    made = Filesystem.load(on[0])
    assert made.read("copy") == NOTES
    assert made.read("d/notes") == NOTES
    assert made.read("d/big") == big  # across a block's end


def test_cp_over_a_longer_file_leaves_only_the_copy(shell):
    on = bin_disk(notes=NOTES, long="x" * 100)
    said(shell, "cp notes long\n", on)
    assert Filesystem.load(on[0]).read("long") == NOTES


def test_a_new_copy_ends_with_the_originals_mode_and_an_old_one_keeps_its_own(shell):
    # A read-only original still copies (made, it is the maker's to write),
    # and the copy ends at the original's mode whatever the umask.
    on = bin_disk(notes=NOTES, old="x")
    made = Filesystem.load(on[0])
    made.chmod("notes", 0o444)
    made.write("prog", "run\n")
    made.chmod("prog", 0o755)
    made.chmod("old", 0o640)
    made.save(on[0])
    said(shell, "umask 77\ncp notes ro\ncp prog exe\ncp notes old\n", on)
    made = Filesystem.load(on[0])
    assert made.read("ro") == NOTES
    assert [made.stat(n).mode for n in ("ro", "exe", "old")] == [0o444, 0o755, 0o640]


def test_what_cp_cannot_do_it_says(shell):
    on = bin_disk(notes=NOTES, other="x")
    typed = "cp notes\ncp nope x\ncp bin x\ncp notes /notes\ncp notes other x\n"
    assert said(shell, typed, on) == (
        "$ cp notes\nusage: cp FROM TO, or cp FROM... DIR\nsh: exit 1\n"
        "$ cp nope x\ncp: nope: no such file or directory\nsh: exit 1\n"
        "$ cp bin x\ncp: bin: is a directory\nsh: exit 1\n"
        "$ cp notes /notes\ncp: notes: is the same file\nsh: exit 1\n"
        "$ cp notes other x\ncp: x: not a directory\nsh: exit 1\n$ \n"
    )
    assert Filesystem.load(on[0]).read("notes") == NOTES


def test_mv_renames_replaces_and_moves_into_directories(shell):
    on = bin_disk(notes=NOTES, old="replaced")
    typed = "mv notes n\nmv n old\nmkdir d\nmkdir e\nmv old e d\ncd d/e\npwd\nls ..\n"
    assert said(shell, typed, on) == (
        "$ mv notes n\n$ mv n old\n$ mkdir d\n$ mkdir e\n$ mv old e d\n"
        "$ cd d/e\n$ pwd\n/d/e\n$ ls ..\ne/\n40 old\n$ \n"
    )
    made = Filesystem.load(on[0])  # checks the moved directory's ..
    assert made.read("d/old") == NOTES


def test_what_mv_cannot_do_it_says(shell):
    on = bin_disk(notes=NOTES)
    typed = "mkdir d\nmv nope x\nmv d d/x\nmv notes bin\nmv notes\nmv notes d x\n"
    assert said(shell, typed, on) == (
        "$ mkdir d\n$ mv nope x\nmv: nope: no such file or directory\nsh: exit 1\n"
        "$ mv d d/x\nmv: d: cannot move there\nsh: exit 1\n"
        "$ mv notes bin\n"  # into bin, as bin/notes
        "$ mv notes\nusage: mv FROM TO, or mv FROM... DIR\nsh: exit 1\n"
        "$ mv notes d x\nmv: x: not a directory\nsh: exit 1\n$ \n"
    )
    made = Filesystem.load(on[0])
    assert made.read("bin/notes") == NOTES


def test_mv_says_what_a_rename_refuses(shell):
    on = bin_disk(notes=NOTES, old="x")
    typed = (
        "mkdir d\nmkdir e\nmkdir d/notes\nmkdir d/e\ntouch d/e/f\n"
        "mv notes d\nmv e d\nmv e old\nmv notes old < old\n"
    )
    out = said(shell, typed, on).split("$ touch d/e/f\n")[1]
    assert out == (
        "$ mv notes d\nmv: notes: would replace a directory\nsh: exit 1\n"
        "$ mv e d\nmv: e: would replace what is there\nsh: exit 1\n"
        "$ mv e old\nmv: e: would replace what is there\nsh: exit 1\n"
        "$ mv notes old < old\nmv: notes: in use\nsh: exit 1\n$ \n"
    )
    assert Filesystem.load(on[0]).read("notes") == NOTES


def test_cp_and_mv_take_the_last_name_past_slashes_and_go_on(shell):
    # What cannot be moved or copied does not stop the rest.
    on = bin_disk(notes=NOTES, a="1", b="2")
    typed = "mkdir d\nmkdir e\nmkdir f\nmv a nope e// d/\ncp /b nope notes d/\ncp d f\n"
    out = said(shell, typed, on).split("$ mkdir f\n")[1]
    assert out == (
        "$ mv a nope e// d/\nmv: nope: no such file or directory\nsh: exit 1\n"
        "$ cp /b nope notes d/\ncp: nope: no such file or directory\nsh: exit 1\n"
        "$ cp d f\ncp: d: is a directory\nsh: exit 1\n$ \n"
    )
    made = Filesystem.load(on[0])
    assert [made.read(f"d/{n}") for n in ("a", "b", "notes")] == ["1", "2", NOTES]
    assert made.stat("d/e")


@pytest.mark.parametrize("program", ["cp", "mv"])
def test_a_path_made_too_long_is_refused(shell, program):
    # DIR ends in slashes, so that DIR and notes are PATH_MAX, then one more.
    fits = "d" + "/" * (L["PATH_MAX"] - len("d" + "notes"))
    for directory, error in (
        (fits, ""),
        (fits + "/", f"{program}: notes: name too long\nsh: exit 1\n"),
    ):
        on = bin_disk(notes=NOTES)
        typed = typed_long("D", directory) + "mkdir d\n"
        out = said(shell, typed + f"{program} notes $D\n", on)
        assert out.endswith(f"$ {program} notes $D\n{error}$ \n")
        made = Filesystem.load(on[0])
        assert made.read("notes" if error else "d/notes") == NOTES


def test_a_copy_has_no_setuid_setgid_or_sticky(shell):
    on = bin_disk(notes=NOTES)
    said(shell, "chmod 7751 notes\ncp notes copy\n", on)
    assert Filesystem.load(on[0]).stat("copy").mode == 0o751


def test_tee_goes_on_past_a_file_that_fails(shell):
    # 20,000 trytes: more than a read, a pipe or a block. A -a after a
    # name is a name.
    big = "".join(chr(ord("a") + n % 26) for n in range(20_000)) + "\n"
    on = bin_disk(big=big, t1="what was there")
    out = said(shell, "tee bin t1 -a < big > out\ntee < big > out2\n", on)
    assert out == (
        "$ tee bin t1 -a < big > out\ntee: bin: is a directory\nsh: exit 1\n"
        "$ tee < big > out2\n$ \n"
    )
    made = Filesystem.load(on[0])
    assert all(made.read(n) == big for n in ("out", "out2", "t1", "-a"))


def test_tee_ends_when_standard_output_or_input_fails(shell):
    on = bin_disk(notes=NOTES)
    assert said(shell, "tee t < notes >&0\ntee < bin\n", on) == (
        "$ tee t < notes >&0\nsh: exit 1\n"
        "$ tee < bin\ntee: is a directory\nsh: exit 1\n$ \n"
    )


def test_stat_says_what_the_disk_has(shell):
    on = bin_disk(etc_init="device null /sbin/nulld\n", notes="x" * (PAGE + 1))
    made = Filesystem.load(on[0])
    made.chown("notes", 7, 9)
    made.chmod("notes", 0o4751)
    made.utimes("notes", -1, 951_782_400)
    made.save(on[0])
    # The chmod is so that it was changed later than it was made.
    typed = "chmod 4750 notes\nstat notes nope /bin\nstat /dev/null\nstat\n"
    out = said(shell, typed, on).removeprefix("$ chmod 4750 notes\n")
    made = Filesystem.load(on[0])

    def block(path: str, name: str, kind: str) -> str:
        s = made.stat(name)
        rows = [
            f"  File: {path}",
            f"  Size: {s.size}  Blocks: {s.blocks}  {kind}",
            f" Inode: {s.number}  Links: {s.links}",
            f"Access: (0{s.mode % 512:03o})  Uid: {s.uid}  Gid: {s.gid}",
        ]
        for what, t in (
            ("Access", s.atime),
            ("Modify", s.mtime),
            ("Change", s.ctime),
            (" Birth", s.btime),
        ):
            day = EPOCH + datetime.timedelta(seconds=t.secs)
            rows.append(f"{what}: {day:%Y-%m-%d %H:%M:%S}.{t.nanos:09} +0000")
        return "\n".join(rows) + "\n"

    s = made.stat("notes")
    assert len({(t.secs, t.nanos) for t in (s.atime, s.mtime, s.ctime, s.btime)}) == 4
    notes = block("notes", "notes", "regular file")
    assert "1969-12-31 23:59:59" in notes and "2000-02-29" in notes
    assert out.startswith(
        f"$ stat notes nope /bin\n{notes}stat: nope: no such file or directory\n"
        f"{block('/bin', 'bin', 'directory')}sh: exit 1\n$ stat /dev/null\n"
    ), out
    assert "character special file\n" in out.split("$ stat /dev/null\n")[1]
    assert out.endswith("$ stat\nusage: stat PATH...\nsh: exit 2\n$ \n")


@pytest.mark.parametrize("program, why", [("cp", "is a directory"), ("mv", "in use")])
def test_a_root_into_a_directory_of_path_max_is_refused(shell, program, why):
    # / has no last name, so the path made is DIR, with no room past it.
    typed = typed_long("D", "d" + "/" * (L["PATH_MAX"] - 1)) + "mkdir d\n"
    out = said(shell, typed + f"{program} / $D\n", bin_disk())
    assert out.endswith(f"$ {program} / $D\n{program}: /: {why}\nsh: exit 1\n$ \n"), out


def test_a_name_one_past_path_max_is_refused(shell):
    typed = typed_long("N", "/" * (L["PATH_MAX"] - 4) + "notes")
    out = said(shell, typed + "stat $N\n")
    assert out.endswith(": name too long\nsh: exit 1\n$ \n"), out


def test_tee_leaves_out_a_file_once_a_write_to_it_fails(shell):
    on = bin_disk(
        programs=(ROOT / "tests/fill.tst",),
        etc_init="device null /sbin/nulld\n",
        notes="x" * 19_000,
    )
    typed = "touch t u\nfill /fill\ntee t /dev/null u < notes > /dev/null\n"
    assert said(shell, typed, on).endswith(
        "> /dev/null\ntee: t: no space left\ntee: u: no space left\nsh: exit 1\n$ \n"
    )


def test_cp_says_that_a_write_failed(shell):
    on = bin_disk(programs=(ROOT / "tests/fill.tst",), notes="x" * 19_000)
    out = said(shell, "touch t\nfill /fill\ncp notes t\n", on)
    assert out.endswith("$ cp notes t\ncp: t: no space left\nsh: exit 1\n$ \n"), out


def test_tee_writes_much_at_a_time(shell):
    # 1,404,825 steps at 1 hart and 1,460,217 at 3, detrytus --stats,
    # 2026-12-23, boot and all; 17,710,799 and 18,728,690 with 243 trytes
    # a write, each of which copies and sums its whole block.
    on = bin_disk(big="x" * 3 * PAGE)
    said(shell, "tee t < big > u\n", on, max_steps=5_000_000)
    assert Filesystem.load(on[0]).read("t") == "x" * 3 * PAGE
