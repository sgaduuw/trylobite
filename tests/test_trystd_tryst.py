"""tryst/trystd, the system library of the programs written in Tryst, from
inside: tests/tststd.tst calls each part and says what it got."""

import datetime
import time

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk
from tests.test_tryst_programs import said, typed_long
from tools import fs

STD = ROOT / "tests" / "tststd.tst"
L = fs.L


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def disk(**texts):
    return bin_disk(programs=(STD,), **texts)


def output(shell, line: str, on) -> str:
    """What one command printed, less the prompts, and what it exited with
    if that was not 0."""
    out = said(shell, line + "\n", on)
    assert out.startswith(f"$ {line}\n") and out.endswith("$ \n"), out
    return out[len(line) + 3 : -3]


def test_the_environment_is_text_by_number_and_by_name(shell):
    # (tests/oddenv.rs has the entries no shell makes, for printenv.)
    on = disk()
    typed = "export A='x=y' B=\ntststd vars B\ntststd vars C\ntststd vars 'A=x'\n"
    out = said(shell, typed, on)
    assert "\nx=y\n" in out
    values = out.split("tststd vars B\n")[1].split("$ ")[0].splitlines()
    assert values[int(values[-1].removeprefix("at "))] == ""
    assert out.count("\nnone\n") == 2


@pytest.mark.parametrize("code", [2**31, -(2**31) - 1, 2**32, (3**27 - 1) // 2])
def test_an_exit_code_reaches_the_shell_whole(shell, code):
    # 2^32 cut to 32 bits would be 0, no failure at all.
    typed = f"tststd exit {code}\necho $?\n"
    assert said(shell, typed, disk()) == (
        f"$ tststd exit {code}\nsh: exit {code}\n$ echo $?\n{code}\n$ \n"
    )


def test_a_sleep_past_the_largest_word_lasts_its_length(shell):
    # The kernel's side is tests/test_wide_time.py's.
    assert output(shell, "tststd wide", disk()) == "true true true\ntrue\n"


def test_utc_agrees_with_python(shell):
    epoch = datetime.datetime(1970, 1, 1)
    dates = [
        epoch - datetime.timedelta(seconds=1),  # 1969
        epoch,
        datetime.datetime(1900, 2, 28, 23, 59),
        datetime.datetime(1969, 1, 1),
        datetime.datetime(2000, 2, 29, 12, 34),
        datetime.datetime(2000, 3, 1) - datetime.timedelta(seconds=1),
        datetime.datetime(2099, 12, 31, 23, 59, 59),
        datetime.datetime(2100, 2, 28, 23, 59, 59),
        datetime.datetime(2100, 3, 1),
        datetime.datetime(1600, 2, 29),
        datetime.datetime(1600, 12, 31),
        datetime.datetime(1900, 3, 1),
        datetime.datetime(2000, 12, 31),
        datetime.datetime(2024, 3, 1),
        datetime.datetime(1, 1, 1),
        datetime.datetime(9999, 12, 31, 23, 59, 59),
        *(epoch + datetime.timedelta(seconds=s) for s in (2**31, 2**32, -(2**31) - 1)),
        epoch + datetime.timedelta(seconds=int(time.time())),
    ]
    seconds = [str(int((d - epoch).total_seconds())) for d in dates]
    typed = "".join(f"T{i}={n}\n" for i, n in enumerate(seconds))
    typed += "tststd utc " + " ".join(f"$T{i}" for i in range(len(dates)))
    on = disk()
    said(shell, typed + " > out\n", on)
    lines = fs.Filesystem.load(on[0]).read("out").splitlines()
    assert lines == [f"{d.year:04}-{d:%m-%d %H:%M:%S %w %j}" for d in dates]


def test_stat_gives_what_the_disk_has(shell):
    # Its owner, group and times all differ, so that none can be another's.
    on = disk(etc_init="device null /sbin/nulld\n", notes="four\n")
    typed = "chown 7:9 notes\nchmod 4751 notes\ncat notes\n"
    out = said(shell, typed + "tststd stat notes bin /dev/null\n", on)
    got = [r.split() for r in out.splitlines() if r[0].isdigit()]
    made = fs.Filesystem.load(on[0])
    s = made.stat("notes")
    assert len({s.uid, s.gid, s.links, s.size}) == 4
    assert s.mtime.secs not in (s.atime.secs, s.ctime.secs)
    for row, name in zip(got[:2], ("notes", "bin"), strict=True):
        s = made.stat(name)
        want = [s.links, s.size, s.mode, s.uid, s.gid, s.mtime.secs]
        assert [int(w) for w in row[1:7]] == want
    assert [(int(r[0]), *r[7:]) for r in got] == [
        (L["T_FILE"], "false", "false"),
        (L["T_DIR"], "true", "false"),
        (L["T_DEV"], "false", "true"),
    ]


def test_a_directory_is_listed_to_its_end(shell):
    on = disk(notes="x")
    longest = "n" * L["NAME_MAX"]
    typed = f"mkdir d\nmkdir e\ntouch d/{longest[:30]}\ncp notes d/.b\ntststd dir d\n"
    out = said(shell, typed, on)
    assert out.endswith(f"dir d\n.b\n{longest[:30]}\nthen {longest[:30]}\n$ \n")
    assert output(shell, "tststd dir e", on) == "then \n"
    assert output(shell, "tststd dir notes", on) == f"sh: exit {-L['E_NOTDIR']}\n"


def test_the_longest_name_is_listed_whole(shell):
    longest = "n" * L["NAME_MAX"]
    on = disk()
    said(
        shell, typed_long("N", longest) + "mkdir d\ntouch d/$N\ntststd dir d > o\n", on
    )
    assert fs.Filesystem.load(on[0]).read("o") == f"{longest}\nthen {longest}\n"


def test_a_file_is_closed_when_dropped(shell):
    # Two opens a turn, one of them left by a failed read.
    assert output(shell, "tststd reopen bin", disk()) == ""


def test_a_path_with_a_0_in_it_is_refused(shell):
    # Cut there it would be a file there is.
    on = disk(notes="x\n")
    assert output(shell, "tststd zero notes", on) == f"sh: exit {-L['E_INVAL']}\n"


@pytest.mark.parametrize("length", [0, 1, 728, 729, 730, 20_000])
def test_a_file_is_read_whole_and_another_made_in_its_place(shell, length):
    text = "".join(chr(ord("a") + n % 26) for n in range(length))
    on = disk(notes=text, to="what was there before\n" * 2000)
    assert output(shell, "tststd copy notes to", on) == ""
    assert fs.Filesystem.load(on[0]).read("to") == f">{text}{length}  -5"


def test_output_keeps_its_first_error(shell):
    out = output(shell, "tststd refused < notes >&0", disk(notes="x\n"))
    assert out == f"sh: exit {-L['E_BADF']}\n"


LINES = "".join(f"line {n:075}\n" for n in range(400))


def test_a_print_cut_at_a_blocks_end_goes_on(shell):
    on = disk()
    # The "ab" puts the ends of the writes out of step with the blocks'.
    said(shell, "echo ab > out\ntststd long >> out\n", on)
    assert fs.Filesystem.load(on[0]).read("out") == "ab\n" + LINES


def test_a_print_a_stop_cut_short_is_made_again(shell):
    # The writer waits for room in the pipe, as nothing reads it before
    # there is a file `go`: stopped there, its write ends with E_INTR.
    on = disk()
    typed = "tststd long | tststd late go > out &\nsleep 1\nkill -STOP %1\njobs\n"
    typed += "kill -CONT %1\ntouch go\nwait\n"
    out = said(shell, typed, on)
    assert "stopped" in out, out
    assert fs.Filesystem.load(on[0]).read("out") == LINES


@pytest.mark.parametrize("made", ["env::args(argc, argv)", "env::vars()"])
def test_a_program_cannot_set_how_many_there_are(tmp_path, made):
    source = tmp_path / "past.tst"

    def build(line):
        source.write_text(
            "use trystd::env;\n"
            "pub fn run(argc: Word, argv: Word) -> Word {\n"
            f"    let mut a = {made};\n"
            f"    {line}\n"
            "    a.at(0).len()\n"
            "}\n"
        )
        return fs.assemble(source)

    build("")  # so that what is refused is the assignment
    with pytest.raises(fs.FsError, match="private"):
        build("a.n = 100;")
