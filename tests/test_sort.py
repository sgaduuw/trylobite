"""bin/sort past what tests/test_text_tools.py asks of it: numbers, keys,
which line stays, and how it fails. Each test passed on the Rust sort first
(docs/decisions/2026-12-23-programs-in-tryst-grep-sort-and-ls.md),
but for those that say they are the Tryst one's alone."""

import random

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk
from tests.test_tryst_programs import said
from tools import fs


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def lines(*words: str) -> str:
    return "".join(f"{w}\n" for w in words)


def sort(shell, args: str, text: str, max_steps: int = 25_000_000) -> str:
    """What `sort ARGS` writes to a file, reading `text`."""
    on = bin_disk(notes=text)
    out = said(shell, f"sort {args} notes > out\n", on, max_steps)
    assert "sh: exit" not in out, out
    return fs.Filesystem.load(on[0]).read("out")


def test_n_orders_numbers_as_written(shell):
    want = [
        "-10",
        "-9.5",
        "-9.25",
        "-0.5",
        "+0",  # and no 0 is below another for its sign
        "-0",
        "0",
        "00.0",
        "abc",  # no number is 0, and equal ones are ordered whole
        "+.5",
        "0.5",
        "00.55",
        "1",
        "007",
        "7.0x",
        "12345678901234567890",
        "12345678901234567891",
    ]
    # The equal ones, as whole lines: "-0" < "0" < "00.0" < "abc", and so on.
    text = want[:]
    random.Random(1).shuffle(text)
    assert text != want
    assert sort(shell, "-n", lines(*text)) == lines(*want)
    assert sort(shell, "-nr", lines(*text)) == lines(*reversed(want))


def test_b_leaves_out_the_blanks_a_key_starts_with(shell):
    text = lines("   b", "\ta", " c", "A")
    assert sort(shell, "", text) == lines("\ta", "   b", " c", "A")
    assert sort(shell, "-b", text) == lines("A", "\ta", "   b", " c")


@pytest.mark.parametrize("args", ["-k2,2", "-k 2,2", "-k2 "])
def test_a_key_past_the_last_field_is_empty_and_comes_first(shell, args):
    text = lines("b x", "z", "a y", "c")
    assert sort(shell, args, text) == lines("c", "z", "b x", "a y")


@pytest.mark.parametrize("args", ["-k 2,1", "-k 3,1"])
def test_a_key_that_ends_before_it_starts_is_empty(shell, args):
    # All alike, so the whole lines decide.
    want = lines("a 2 x", "b 1 y", "c 0 w")
    assert sort(shell, args, lines("b 1 y", "a 2 x", "c 0 w")) == want


def test_fields_with_a_separator_may_be_empty(shell):
    text = lines("a::3", "b:1:", "c", "d:0:9")
    assert sort(shell, "-t: -k2,2", text) == lines("a::3", "c", "d:0:9", "b:1:")
    assert sort(shell, "-t : -k3n", text) == lines("b:1:", "c", "a::3", "d:0:9")


def test_u_keeps_the_first_of_each_key(shell):
    text = lines("b 1", "a 1", "B 2", "c 1", "d 2", "a 0")
    assert sort(shell, "-u -k2,2", text) == lines("a 0", "b 1", "B 2")
    assert sort(shell, "-ur -k2,2", text) == lines("B 2", "b 1", "a 0")
    assert sort(shell, "-uf", lines("b", "A", "B", "a")) == lines("A", "b")
    assert sort(shell, "-un", lines("1.0", "01", "2", "1")) == lines("1.0", "2")


def test_lines_with_equal_keys_are_then_compared_whole(shell):
    text = lines("b 1", "a 1", "c 1")
    assert sort(shell, "-k2,2", text) == lines("a 1", "b 1", "c 1")
    assert sort(shell, "-r -k2,2", text) == lines("c 1", "b 1", "a 1")


def test_what_f_takes_as_equal(shell):
    text = lines("b", "[", "A", "a", "B", "Z", "z", "_")
    assert sort(shell, "-f", text) == lines("A", "a", "B", "b", "Z", "z", "[", "_")


def test_an_empty_input_gives_nothing_and_a_last_line_its_newline(shell):
    assert sort(shell, "", "") == ""
    assert sort(shell, "", "\n") == "\n"
    assert sort(shell, "", "b\n\na") == "\na\nb\n"


def test_files_and_standard_input_are_sorted_together(shell):
    on = bin_disk(one="c\na", two="b\n")
    out = said(shell, "echo bb | sort one - two\nsort -- one two\n", on)
    assert out == (
        "$ echo bb | sort one - two\na\nb\nbb\nc\n$ sort -- one two\na\nb\nc\n$ \n"
    )


def test_an_input_that_cannot_be_read_leaves_the_output_alone(shell):
    on = bin_disk(one="c\na\n", kept="as it was\n")
    out = said(shell, "sort -o kept one nope\nsort -okept one bin\n", on)
    assert out == (
        "$ sort -o kept one nope\nsort: nope: no such file or directory\n"
        "sh: exit 2\n$ sort -okept one bin\nsort: bin: is a directory\n"
        "sh: exit 2\n$ \n"
    )
    assert fs.Filesystem.load(on[0]).read("kept") == "as it was\n"


def test_o_may_be_one_of_the_inputs(shell):
    on = bin_disk(one="c\na\n", two="b\n" * 3)
    assert said(shell, "sort -uo one one two\n", on) == "$ sort -uo one one two\n$ \n"
    assert fs.Filesystem.load(on[0]).read("one") == "a\nb\nc\n"


def test_an_output_that_fails_is_named(shell):
    out = said(
        shell, "sort -o bin notes\nsort notes < notes >&0\n", bin_disk(notes="x")
    )
    assert out == (
        "$ sort -o bin notes\nsort: bin: is a directory\nsh: exit 2\n"
        "$ sort notes < notes >&0\nsort: standard output: bad descriptor\n"
        "sh: exit 2\n$ \n"
    )


@pytest.mark.parametrize(
    "args",
    ["-k0", "-k", "-kx", "-k1.2", "-k12345", "-k1,", "-k1x", "-t", "-tab", "-nq", "-o"],
)
def test_what_is_no_option_is_refused(shell, args):
    usage = "usage: sort [-bfnru] [-t C] [-k N[,M]] [-o FILE] [FILE]...\nsh: exit 2\n"
    assert said(shell, f"sort {args}\n", bin_disk()) == f"$ sort {args}\n{usage}$ \n"


@pytest.mark.parametrize("args", ["", "-n -k2,2", "-u -k2,2"])
def test_ten_thousand_lines_against_python(shell, args):
    # The key is one of 100, so most lines meet an equal one; with -u the
    # first of each in the input stays, which only a stable sort keeps.
    rng = random.Random(1958)
    text = [
        f"{''.join(rng.choice('abcde') for _ in range(rng.randint(1, 6)))}"
        f" {rng.randint(0, 99)}"
        for _ in range(10_000)
    ]
    got = sort(shell, args, lines(*text), 600_000_000).splitlines()
    if not args:
        assert got == sorted(text)
    elif "-n" in args:
        assert got == sorted(text, key=lambda w: (int(w.split(" ")[1]), w))
    else:
        first = {}
        for w in text:
            first.setdefault(w.split(" ")[1], w)
        assert got == [first[k] for k in sorted(first)]


# Characters past 9,841 are two trytes, the first below 0; the Rust sort cut
# each tryte to a byte, so the rest are the Tryst one's alone.
CLEF, NEXT, GRIN = "\U0001d11e", "\U0001d11f", "\U0001f600"
LAST_ONE_TRYTE = chr(9841)
assert ord(CLEF) == 12 * 9842 + 966


def to_trytes(text: str) -> list[int]:
    out = []
    for n in map(ord, text):
        out += [n] if n <= 9841 else [-(n // 9842), n % 9842]
    return out


def to_text(trytes: list[int]) -> str:
    out, high = "", 0
    for t in trytes:
        if t < 0:
            high = -t
        else:
            out += chr(high * 9842 + t)
            high = 0
    return out


def sort_text(shell, args: str, words: list[str]) -> list[str]:
    on = bin_disk()
    made = fs.Filesystem.load(on[0])
    made.write_trytes("notes", to_trytes(lines(*words)))
    made.save(on[0])
    out = said(shell, f"sort {args} notes > out\n", on)
    assert "sh: exit" not in out, out
    return to_text(fs.Filesystem.load(on[0]).read_trytes("out")).splitlines()


def test_characters_are_ordered_by_code_point(shell):
    want = ["a", "z", "é", "φ", LAST_ONE_TRYTE, CLEF, CLEF + "a", NEXT, GRIN]
    assert sort_text(shell, "", want[::-1]) == want
    assert sort_text(shell, "-r", want) == want[::-1]


def test_f_folds_a_to_z_alone_and_never_half_a_character(shell):
    want = ["b", "É", "é", LAST_ONE_TRYTE, CLEF, NEXT, GRIN]
    assert sort_text(shell, "-f", want[::-1]) == want
    # Their second trytes are those of A and a.
    low, high = chr(12 * 9842 + 65), chr(12 * 9842 + 97)
    assert sort_text(shell, "-uf", [high, "A", low, "a"]) == ["A", low, high]
