"""bin/grep past what tests/test_file_tools.py asks of it: lines at the edge
of what it looks at whole, endings, and output that fails. Each test passed
on the Rust grep first
(docs/decisions/2026-12-23-programs-in-tryst-grep-sort-and-ls.md),
but for those that say how the
two differ."""

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk
from tests.test_tryst_programs import said
from tools import fs

LINE = 729  # the longest line grep looks at whole


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def pieces(text: str) -> list[str]:
    """The lines grep looks at: text's, those longer than LINE cut. (The
    Rust one also saw an empty line after one of exactly LINE, or of a
    multiple of it, which -v then said.)"""
    lines = text.split("\n")
    if lines[-1] == "":
        lines.pop()
    return [
        line[at : at + LINE]
        for line in lines
        for at in range(0, max(len(line), 1), LINE)
    ]


def grep(shell, args: str, text: str) -> str:
    """What `grep ARGS` writes to a file, reading `text`."""
    on = bin_disk(notes=text)
    said(shell, f"grep {args} notes > out\n", on)
    return fs.Filesystem.load(on[0]).read("out")


@pytest.mark.parametrize("length", [LINE - 1, LINE, LINE + 1, 2 * LINE])
@pytest.mark.parametrize("v", ["", "-v "])
def test_a_line_longer_than_grep_looks_at_is_taken_in_parts(shell, length, v):
    # The z is the last of its line, so the first of a part at LINE + 1.
    text = "one\n" + "y" * (length - 1) + "z\nlast\n"
    want = [p for p in pieces(text) if ("z" in p) != bool(v)]
    assert grep(shell, f"{v}z", text) == "".join(f"{p}\n" for p in want)


@pytest.mark.parametrize("text", ["pie", "a\npie", "pie\n\n", "\n\npie\n", "", "\n"])
@pytest.mark.parametrize("args", ["pie", "-v pie", "''", "-v ''"])
def test_a_last_line_needs_no_newline_and_an_empty_text_is_in_every_line(
    shell, text, args
):
    invert, what = args.startswith("-v"), "" if args.endswith("''") else "pie"
    want = [p for p in pieces(text) if (what in p) != invert]
    assert grep(shell, args, text) == "".join(f"{p}\n" for p in want)


def test_a_text_is_found_wherever_it_starts_over(shell):
    text = "aab\nabab\naabaab\nba\nb\n"
    assert grep(shell, "abaa", text) == "aabaab\n"
    assert grep(shell, "aab", text) == "aab\naabaab\n"


def test_a_complaint_keeps_its_place_among_the_lines(shell):
    out = said(shell, "grep a one nope two\n", bin_disk(one="a1\n", two="a2\n"))
    assert out == (
        "$ grep a one nope two\none:a1\ngrep: nope: no such file or directory\n"
        "two:a2\nsh: exit 2\n$ \n"
    )


def test_output_that_fails_is_exit_2(shell):
    # Descriptor 1 is a file open only to read.
    out = said(shell, "grep x < notes >&0\n", bin_disk(notes="x\n"))
    assert out == "$ grep x < notes >&0\nsh: exit 2\n$ \n"


def test_output_that_fails_for_a_named_file_is_said(shell):
    out = said(shell, "grep x notes < notes >&0\n", bin_disk(notes="x\n"))
    assert out == (
        "$ grep x notes < notes >&0\ngrep: notes: bad descriptor\nsh: exit 2\n$ \n"
    )


def test_a_directory_is_not_read(shell):
    assert said(shell, "grep x bin\n", bin_disk()) == (
        "$ grep x bin\ngrep: bin: is a directory\nsh: exit 2\n$ \n"
    )


def test_a_line_is_said_before_the_next_is_waited_for(shell):
    # What writes the pipe has not ended when the output is looked at.
    on = bin_disk(programs=(ROOT / "tests" / "tststd.tst",))
    typed = "tststd hold go | grep a > out &\nsleep 1\necho now\ncat out\n"
    out = said(shell, typed + "touch go\nwait\n", on)
    assert "\nnow\n$ cat out\ncab\n" in out


# U+1D11E is two trytes, -12 and 966, and 966 is the Greek letter phi. The
# Rust grep cut a tryte to a byte, so it could look for neither.
CLEF = (-12, 966)
PHI = "\u03c6"


def test_a_character_is_not_found_inside_another(shell):
    on = bin_disk()
    made = fs.Filesystem.load(on[0])
    made.write_trytes("notes", [*CLEF, 10, *CLEF, 966, 10, 966, 10, 97, 10])
    made.save(on[0])
    said(shell, f"grep {PHI} notes > out\ngrep -v {PHI} notes > not\n", on)
    made = fs.Filesystem.load(on[0])
    assert made.read_trytes("out") == [*CLEF, 966, 10, 966, 10]
    assert made.read_trytes("not") == [*CLEF, 10, 97, 10]


def test_a_character_is_not_cut_in_two(shell):
    # Its first tryte is the last there is room for.
    on = bin_disk()
    made = fs.Filesystem.load(on[0])
    made.write_trytes("notes", [97] * (LINE - 1) + [*CLEF, 98, 10])
    made.save(on[0])
    said(shell, "grep b notes > out\n", on)
    assert fs.Filesystem.load(on[0]).read_trytes("out") == [*CLEF, 98, 10]
