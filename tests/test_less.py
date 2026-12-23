"""bin/less, the pager, driven through the shell on a console of a known
size (detrytus --console-size). Keys come from the console's input as a
terminal sends them; what the pager drew is ANSI sequences, a whole
screen each time, so the tests split the output into those screens and
read their rows. Every key draws a screen, a digit of a count too."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tools.fs import Filesystem

NUMBERS = "".join(f"line {i}\n" for i in range(1, 31))
SIZE = (10, 40)  # rows, columns: 9 rows of text and the status line


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def session(shell, typed: str, size=SIZE, disk=None, **texts: str) -> str:
    result = run_image(
        shell,
        input=typed,
        disk=disk or bin_disk(numbers=NUMBERS, **texts),
        console_size=size,
        max_steps=60_000_000,
    )
    assert result.exit_code == 0, result.console
    return re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)


def screens(out: str) -> list[list[str]]:
    """Each screen the pager drew, as its rows, without the sequences."""
    frames = out.split("\x1b[?25l\x1b[H")[1:]
    shown = []
    for frame in frames:
        frame = frame.split("\x1b[?25h")[0]
        plain = re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", frame)
        shown.append(plain.replace("\r", "").split("\n"))
    return shown


def test_paging_through_a_file(shell):
    out = session(shell, "less numbers\r Gg5jq")
    first, down, end, top, _, five = screens(out)
    assert first == [f"line {i}" for i in range(1, 10)] + ["numbers"]
    assert down == [f"line {i}" for i in range(10, 19)] + [":"]
    assert end == [f"line {i}" for i in range(22, 31)] + ["(END)"]
    assert top == first
    assert five[0] == "line 6"
    assert out.rstrip().endswith("$")  # back at the shell's prompt
    assert "sh: exit" not in out


def test_counts_and_going_to_a_line(shell):
    out = session(shell, "less numbers\r12g3kGkq")
    _, _, _, twelve, _, nine, end, up = screens(out)
    assert twelve[0] == "line 12"
    assert nine[0] == "line 9"
    assert end[-1] == "(END)"
    assert up[0] == "line 21" and up[-1] == ":"


def test_searching_shows_and_marks_matches(shell):
    out = session(shell, "less numbers\r/line 2\rnn?ine 1\rNq")
    # The screens drawn while a search is typed say it on the last row.
    typing = [s for s in screens(out) if s[-1][:1] in "/?"]
    assert typing[6][-1] == "/line 2"
    shown = [s for s in screens(out) if s[-1][:1] not in "/?"]
    found, again, third, back, forward = shown[1:]
    # The search starts after the first row's line: line 2 is next.
    assert found[0] == "line 2"
    assert again[0] == "line 20"
    assert third[0] == "line 21"
    assert back[0] == "line 19"
    # No line after 19 holds "ine 1".
    assert forward[0] == "line 19" and forward[-1] == "Pattern not found"
    assert "\x1b[7mline 2\x1b[27m" in out


def test_a_search_that_finds_nothing_says_so(shell):
    out = session(shell, "less numbers\r/zebra\rq")
    assert screens(out)[-1][-1] == "Pattern not found"


def test_long_lines_wrap_and_tabs_expand(shell):
    long = "x" * 90 + "\n" + "a\tb\x01c\n"
    out = session(shell, "less long\rq", long=long)
    first = screens(out)[0]
    assert first[:4] == ["x" * 40, "x" * 40, "x" * 10, "a       b^Ac"]
    assert first[4] == "~"
    assert first[-1] == "(END)"


def test_less_reads_a_pipe_and_takes_keys_from_the_console(shell):
    out = session(shell, "cat numbers | less\rGq\recho after\r")
    first, end = screens(out)
    assert first[0] == "line 1" and first[-1] == ":"  # no name for a pipe
    assert end[-1] == "(END)"
    assert "$ echo after\nafter\n" in out


def test_without_a_console_less_copies(shell):
    out = session(shell, "less numbers | wc\rless nothing\rless\r")
    assert "$ less numbers | wc\n30 60 231\n" in out
    assert "less: nothing: no such file or directory\nsh: exit 1\n" in out
    assert "$ less\nless: missing filename\nsh: exit 1\n" in out


def test_a_terminals_own_keys(shell):
    keys = ["B", "OB", "A", "6~", "5~", "F", "H", "4~", "1~", "1;5B", "5;6~", "9~"]
    typed = "".join("\x1b" + (k if k[0] == "O" else f"[{k}") for k in keys)
    out = session(shell, f"less numbers\r{typed}q")
    # An escape draws a screen too, and a sequence less does not know none
    # of its own: the first row after each key's last tryte.
    tops = [s[0] for s in screens(out)][2::2]
    want = [2, 3, 2, 11, 2, 22, 1, 22, 1, 2, 11]
    # `9~` draws none: with one of its own the list would be longer.
    assert tops == [f"line {n}" for n in want]


def test_ctrl_c_is_a_key_that_ends_a_search(shell):
    # The console server holds 81 keys nobody has read: past them, Ctrl-C
    # comes once less has the console, and not to the shell's child.
    out = session(shell, "less numbers\r" + "r" * 100 + "/ab\x03jq")
    last = [s[-1] for s in screens(out)][-5:]
    assert last == ["/", "/a", "/ab", "numbers", ":"]
    assert "killed" not in out


def test_typing_a_search(shell):
    # Backspace takes a character back, and with none left the search; an
    # empty search is the one before; Escape ends it.
    out = session(shell, "less numbers\r/x\x7f\x08/\r/line 9\r/\x1b?\rq")
    rows = [s[-1] for s in screens(out)]
    assert rows[:6] == ["numbers", "/", "/x", "/", "numbers", "/"]
    assert rows[6] == "No previous search"
    found = [s for s in screens(out) if s[0] == "line 9"]
    assert [s[-1] for s in found] == [":", "/", ":", "?", "Pattern not found"]


def test_characters_past_a_byte_take_a_column_each(shell):
    out = session(shell, "less wide\r/\u20ac\rq", wide="\u20ac" * 45 + "\n\u00ac\n")
    first = screens(out)[0]
    assert first[:3] == ["\u20ac" * 40, "\u20ac" * 5, "\u00ac"]
    # \u00ac is \u20ac's low octet, and no match for it.
    assert out.count("\x1b[7m\u00ac") == 0
    assert "\x1b[7m" + "\u20ac" * 40 + "\x1b[27m" in out


def test_a_character_of_two_trytes_is_one_column(shell):
    # The console prints its second tryte alone, and nothing for the first,
    # which is below 0: 40 of them fill the row.
    disk = bin_disk()
    fs = Filesystem.load(disk[0])
    fs.write_trytes("wide", [-12, ord("x")] * 40 + [ord(c) for c in "\nend\n"])
    fs.save(disk[0])
    out = session(shell, "less wide\rq", disk=disk)
    assert screens(out)[0][:2] == ["x" * 40, "end"]


def test_a_file_on_standard_input(shell):
    out = session(shell, "less < numbers\rGq\rless - < numbers\rq\recho after\r")
    first, end, dash = screens(out)
    assert first == dash and first[-1] == ":"
    assert end[-1] == "(END)"
    assert "$ echo after\nafter\n" in out


def test_an_empty_file_and_line_ends(shell):
    out = session(shell, "less none\r jq\rless dos\rq", none="", dos="a\r\nb\rc")
    *none, dos = screens(out)
    assert none == [["~"] * 9 + ["(END)"]] * 3
    assert dos[:3] == ["a", "b^Mc", "~"]


def test_a_console_that_does_not_know_its_size_is_24_by_80(shell):
    out = session(shell, "less numbers\rq", size=None)
    (first,) = screens(out)
    assert first == [f"line {i}" for i in range(1, 24)] + ["numbers"]


def test_a_status_line_is_no_wider_than_the_screen(shell):
    out = session(shell, "less numbers\rGq", size=(3, 5))
    assert [s[-1] for s in screens(out)] == ["numb", "(END"]


def test_less_refuses_options_and_directories(shell):
    out = session(shell, "less -x\rless a b\rless ''\rless /bin\r")
    usage = "usage: less [FILE]\nsh: exit 1\n"
    assert out == (
        f"$ less -x\n{usage}$ less a b\n{usage}"
        "$ less ''\nless: : no such file or directory\nsh: exit 1\n"
        "$ less /bin\nless: /bin: is a directory\nsh: exit 1\n$ \n"
    )


def test_a_typed_character_is_not_home(shell):
    # \u4ce2 is 19,682: the console gives it as a tryte of -1.
    out = session(shell, "less numbers\rj\u4ce2q")
    assert [s[0] for s in screens(out)] == ["line 1", "line 2", "line 2"]


def test_a_line_past_the_last_is_the_last_lines_start(shell):
    wrapped = "a\nb\n" + "".join(chr(33 + i % 90) for i in range(100))
    out = session(shell, "less wrapped\r9GGq", size=(5, 10), wrapped=wrapped)
    _, _, start, end = screens(out)
    assert start[0] == "".join(chr(33 + i) for i in range(10))
    assert end[-1] == "(END)" and start[-1] == ":"


def test_half_a_screen_down_and_up(shell):
    out = session(shell, "less numbers\rdd\x15q")
    assert [s[0] for s in screens(out)] == ["line 1", "line 6", "line 11", "line 6"]


def test_enter_as_two_characters_is_one_key(shell):
    out = session(shell, "less numbers\r\r\n\n\rq")
    assert [s[0] for s in screens(out)] == ["line 1", "line 2", "line 3", "line 4"]


def test_n_goes_on_the_way_the_search_went(shell):
    out = session(shell, "less numbers\r20g?line\rnNq")
    assert [s[0] for s in screens(out)][-3:] == ["line 19", "line 18", "line 19"]


def test_a_search_wider_than_the_screen_shows_its_end(shell):
    out = session(shell, "less numbers\r/abcdefgh\x1bq", size=(3, 6))
    assert screens(out)[-2][-1] == "/efgh"
