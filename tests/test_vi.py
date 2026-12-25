"""bin/vi, the screen editor, driven through the shell. Keys come from
the console's input as a terminal would send them (a CR for Enter, ESC
for Escape, ESC [ A for the up arrow); what the editor drew is ANSI
sequences, so the tests judge it by the file it wrote, its exit code
and the messages on its status line."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tools.fs import Filesystem, L

ESC = "\x1b"
UP = ESC + "[A"
NOTES = "one\ntwo\nthree\n"


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def edit(shell, typed: str, trytes: dict[str, list[int]] | None = None, **texts: str):
    """Run typed through the shell on a disk with texts, and files of
    trytes; the console's output after boot, and the filesystem
    afterwards."""
    disk = bin_disk(**texts)
    if trytes:
        fs = Filesystem.load(disk[0])
        for name, content in trytes.items():
            fs.write_trytes(name, content)
        fs.save(disk[0])
    result = run_image(shell, input=typed, disk=disk, max_steps=80_000_000)
    assert result.exit_code == 0, result.console
    return result.after_boot, Filesystem.load(disk[0])


def vi_exit(out: str) -> int:
    """The editor's exit code: the first process to end after the shell
    started it."""
    _, found, after = out.partition("$ vi ")
    assert found, out
    codes = re.findall(r"process \d+ exited with code (-?\d+)", after)
    assert codes, out
    return int(codes[0])


def test_a_new_file_is_written_with_wq(shell):
    out, fs = edit(shell, f"vi new\riline one\rline two{ESC}:wq\rcat new\r")
    assert '"new" [New]' in out
    assert '"new" 2L, 18B written' in out
    assert vi_exit(out) == 0
    assert fs.read("new") == "line one\nline two\n"
    assert "$ cat new\nline one\nline two\n$ " in out


def test_normal_mode_changes(shell):
    # dd takes "one" and p puts it below "two"; x takes the t of
    # "three"; o opens a line below for "four"; A appends to it.
    out, fs = edit(
        shell,
        f"vi notes\rddpjx{ESC}o4{ESC}A!{ESC}:wq\r",
        notes=NOTES,
    )
    assert '"notes" 3L, 14B' in out
    assert vi_exit(out) == 0
    assert fs.read("notes") == "two\none\nhree\n4!\n"


def test_counts_words_and_undo(shell):
    # 2dd takes two lines and x the f of "first"; u twice brings them
    # back, a third u has nothing left, and Ctrl-R makes the 2dd again.
    # G goes to the last line, w to its next word, and D cuts the rest
    # of the line.
    out, fs = edit(
        shell,
        "vi text\r2ddxuuu\x12GwD:x\r",
        text="a b\nc d\nfirst second third\n",
    )
    assert "Already at oldest change" in out
    assert vi_exit(out) == 0
    assert fs.read("text") == "first \n"


def test_undoing_every_change_leaves_nothing_to_write(shell):
    out, fs = edit(shell, f"vi notes\rddxiz{ESC}uuu:q\r", notes=NOTES)
    assert "No write since" not in out
    assert vi_exit(out) == 0
    assert fs.read("notes") == NOTES


def test_operators_with_motions(shell):
    # dw takes a word; cw changes one, not the blank after it; d$ cuts to
    # the line's end; 2dw two words; de to a word's end; cc a whole line.
    out, fs = edit(
        shell,
        f"vi t\rdwcwB{ESC}wd$j02dwjdejcc7{ESC}:wq\r",
        t="alpha beta gamma delta\none two three\nfour five six\nseven\n",
    )
    assert vi_exit(out) == 0
    assert fs.read("t") == "B \nthree\n five six\n7\n"


def test_yank_put_and_repeat(shell):
    # yw copies a word and P puts it before the cursor; dw and . take
    # two words; xp swaps two characters.
    out, fs = edit(
        shell,
        "vi t\rywjPk0dw.Gxp:wq\r",
        t="one two three\nx\nab\n",
    )
    assert vi_exit(out) == 0
    assert fs.read("t") == "three\none x\nba\n"


def test_repeat_an_insert(shell):
    out, fs = edit(shell, f"vi notes\rA!{ESC}j.j.gg~:wq\r", notes=NOTES)
    assert vi_exit(out) == 0
    assert fs.read("notes") == "One!\ntwo!\nthree!\n"


def test_finding_characters_and_brackets(shell):
    # % goes to the bracket that matches; f and F find a character, ;
    # finds it again and , the other way; ct changes up to one.
    out, fs = edit(
        shell,
        f"vi t\rf(%xj0f,;Dj0f-;,xj0ctoX{ESC}:wq\r",
        t="call(a, (b), c) end\na,b,c,d\nx-y-z\none two\n",
    )
    assert vi_exit(out) == 0
    assert fs.read("t") == "call(a, (b), c end\na,b\nxy-z\nXo\n"


def test_search(shell):
    # /ban finds the next banana and n the one after, then round to the
    # first again; ? searches backwards; d/split deletes up to a match;
    # a pattern ending in $ matches only at a line's end.
    out, fs = edit(
        shell,
        "vi t\r/ban\rnnx?err\rD/zzz\rd/split\rgg/a$\rx:wq\r",
        t="apple\nbanana\ncherry\nbanana split\n",
    )
    assert "search hit BOTTOM, continuing at TOP" in out
    assert "Pattern not found: zzz" in out
    assert vi_exit(out) == 0
    assert fs.read("t") == "apple\nanan\ncsplit\n"


def test_quit_refuses_to_lose_changes(shell):
    out, fs = edit(shell, "vi notes\rdd:q\r:q!\rcat notes\r", notes=NOTES)
    assert "No write since last change (add ! to override)" in out
    assert vi_exit(out) == 0
    assert fs.read("notes") == NOTES


def test_insert_mode_keys(shell):
    # An arrow's sequence starts with an escape but leaves insert mode
    # on; Backspace at a line's start joins it to the line before; Enter
    # splits a line.
    out, fs = edit(
        shell,
        f"vi notes\rjA2{UP}1{ESC}jI\x7f-{ESC}$i\r{ESC}:wq\r",
        notes=NOTES,
    )
    assert vi_exit(out) == 0
    assert fs.read("notes") == "one1-two\n2\nthree\n"


def test_command_line_and_writing_elsewhere(shell):
    out, fs = edit(
        shell,
        "vi notes\r:3\rx:w copy\r:nonsense\r:q!\r",
        notes=NOTES,
    )
    assert '"copy" 3L, 13B written' in out
    assert "Not an editor command: nonsense" in out
    assert vi_exit(out) == 0
    assert fs.read("copy") == "one\ntwo\nhree\n"
    assert fs.read("notes") == NOTES


def test_input_ending_with_changes_unwritten(shell):
    out, fs = edit(shell, "vi notes\rdd", notes=NOTES)
    assert "vi: input ended, changes saved in notes.save\n" in out
    assert vi_exit(out) == 1
    assert fs.read("notes") == NOTES
    assert fs.read("notes.save") == "two\nthree\n"
    assert fs.stat("notes.save").mode == 0o600


def test_input_ending_saves_over_no_earlier_copy(shell):
    texts = {"notes": NOTES, "notes.save": "first\n", "notes.save.1": "second\n"}
    out, fs = edit(shell, "vi notes\rdd", **texts)
    assert "changes saved in notes.save.2\n" in out
    assert fs.read("notes.save") == "first\n"
    assert fs.read("notes.save.1") == "second\n"
    assert fs.read("notes.save.2") == "two\nthree\n"


def test_input_ending_with_no_file_name(shell):
    out, fs = edit(shell, "vi\rinew")
    assert "changes saved in vi.save\n" in out
    assert fs.read("vi.save") == "new\n"


def test_input_ending_where_nothing_can_be_saved(shell):
    # The name is as long as one may be, so .save does not fit.
    name = "n" * L["NAME_MAX"]
    out, fs = edit(shell, f"vi {name}\rdd", **{name: NOTES})
    assert "vi: input ended, changes not saved: name too long\n" in out
    assert vi_exit(out) == 1
    assert fs.read(name) == NOTES


def signalled(shell, keys: str, *signals: str, notes: str = NOTES):
    """vi, process 12, waiting for a key on a pipe that stays open after
    keys, gets signals; its output up to its end, and the filesystem."""
    kills = "sleep 4000000\n" + "".join(f"kill -{s} 12\n" for s in signals)
    typed = "sh /kills &\r"
    typed += f"sh -c 'echo {keys}; sleep 9000000' | vi notes\rexit\r"
    disk = bin_disk(notes=notes, kills=kills)
    result = run_image(shell, input=typed, disk=disk, max_steps=80_000_000)
    before, ended, _ = result.after_boot.partition("process 12 exited with code ")
    assert ended, result.console
    # The signal ended it, not the pipe, which its writer still held.
    assert "process 14 exited" not in before, before
    return before, Filesystem.load(disk[0])


@pytest.mark.parametrize("signals", [("TERM",), ("HUP",), ("PIPE",)])
def test_a_signal_saves_changes_unwritten(shell, signals):
    out, fs = signalled(shell, "dd", *signals)
    assert "vi: input ended, changes saved in notes.save\n" in out
    assert fs.read("notes") == NOTES
    assert fs.read("notes.save") == "two\nthree\n"


def test_signals_while_it_saves_do_not_stop_it(shell):
    # Standard input's number is free once a signal closed it, so the copy
    # gets it: one more signal must not close that.
    notes = "one\n" + "x" * 80 + "\n" + "a line of text\n" * 1000
    out, fs = signalled(shell, "dd", "HUP", *["TERM"] * 40, notes=notes)
    assert "vi: input ended, changes saved in notes.save\n" in out
    assert fs.read("notes.save") == notes.removeprefix("one\n")


def test_a_signal_with_nothing_changed_saves_nothing(shell):
    _, fs = signalled(shell, "j", "TERM")
    assert "notes.save" not in [name for name, _ in fs.listdir("/")]


def pairs(text: str) -> list[int]:
    """text as a file holds it: a character past 9,841 is two trytes."""
    out: list[int] = []
    for c in map(ord, text):
        lead, rest = divmod(c - 9842, 9842)
        out += [c] if c < 9842 else [-1 - lead, rest]
    return out


def last_screen(out: str) -> list[str]:
    """The rows of the last screen the first editor in out drew."""
    drawn = out.partition("\x1b[?1049l")[0].rpartition(ESC + "[H")[0]
    drawn = drawn.rpartition(ESC + "[H")[2]
    return [row.partition(ESC)[0] for row in drawn.replace("\r", "").split("\n")]


def test_text_typed_after_an_arrow_is_not_lost(shell):
    # The arrow starts as an Escape, which with nothing typed yet undoes
    # the insert's copy: what comes after the arrow is still a change, one
    # that :q refuses to lose and u takes back.
    out, fs = edit(shell, f"vi notes\ri{ESC}[CZ{ESC}:q\ru:w u\r:q!\r", notes=NOTES)
    assert "No write since last change" in out
    assert fs.read("u") == NOTES
    assert fs.read("notes") == NOTES


def test_repeating_an_insert_with_an_arrow_in_it(shell):
    # . types what was typed: a, b, left, c.
    out, fs = edit(shell, f"vi notes\riab{ESC}[Dc{ESC}j0.:wq\r", notes=NOTES)
    assert vi_exit(out) == 0
    assert fs.read("notes") == "acbone\nacbtwo\nthree\n"


def test_an_unknown_key_changes_nothing(shell):
    # F5 (ESC [ 1 5 ~) while inserting, and in normal mode.
    out, fs = edit(shell, f"vi notes\ria{ESC}[15~b{ESC}{ESC}[15~x:wq\r", notes=NOTES)
    assert "Unknown command" not in out
    assert vi_exit(out) == 0
    assert fs.read("notes") == "aone\ntwo\nthree\n"


def test_escape_then_o_opens_a_line(shell):
    # Not a key's sequence, though some terminals can send ESC O A.
    out, fs = edit(shell, f"vi notes\rjiA{ESC}OAbc{ESC}:wq\r", notes=NOTES)
    assert vi_exit(out) == 0
    assert fs.read("notes") == "one\nAbc\nAtwo\nthree\n"


def test_input_ending_after_an_insert_of_nothing(shell):
    # Escape is the last key: the insert is over, and changed nothing.
    out, _ = edit(shell, f"vi notes\rix\x7f{ESC}", notes=NOTES)
    assert "changes not written" not in out
    assert vi_exit(out) == 0


def test_characters_past_ascii(shell):
    # A word may hold them, and they show. One past 9,841 is two trytes,
    # which the console cannot show: one blank, though the second has a
    # tab's code (U+267B).
    text = "caf\u00e9 \u20ac5 \u267b\u26d3|\u0085|\n"
    out, fs = edit(shell, f"vi t\rdw$iz{ESC}:wq\r", {"t": pairs(text)})
    assert last_screen(out)[0] == "\u20ac5   | z|"
    assert f"{ESC}[1;8H" in out  # the cursor on the z
    assert fs.read_trytes("t") == pairs("\u20ac5 \u267b\u26d3|\u0085z|\n")


def test_a_screen_scrolled_sideways(shell):
    # The cursor at column 100 of 80: the tab before column 21 shows its
    # last blanks only.
    out, _ = edit(shell, "vi t\r$:q!\r", t="a" * 18 + "\t" + "b" * 77 + "\nc\n")
    assert last_screen(out)[:2] == ["  " + " " + "b" * 77, ""]


def test_undo_puts_the_cursor_where_the_text_taken_began(shell):
    # As the Rust vi, and Unix's: d back over lines, then u.
    _, fs = edit(shell, f"vi t\rG3dbuiX{ESC}:wq\r", t="aa bb\ncc dd\nee ff\n")
    assert fs.read("t") == "Xaa bb\ncc dd\nee ff\n"


def test_repeating_an_insert_with_two_arrows_up(shell):
    # Up twice keeps the column, past the short line, typed or repeated.
    part = "abcdef\nx\nabcdef\n"
    _, fs = edit(shell, f"vi t\r3G$i{UP}{UP}Z{ESC}G$.:wq\r", t=part + part)
    assert fs.read("t") == "abcdeZf\nx\nabcdef\n" * 2


@pytest.mark.parametrize("keys", ["$cc", "lllcc", "$cj"])
def test_an_arrow_after_cc_goes_to_the_same_column(shell, keys):
    # The new line is empty and the cursor at its start: down is there too.
    typed = f"vi t\r{keys}{ESC}[BZ{ESC}:w u\r:q!\r"
    _, fs = edit(shell, typed, t="abcdef\nabcdef\nabcdef\n")
    assert fs.read("u").splitlines()[1] == "Zabcdef"


def test_e_goes_on_from_half_a_character(shell):
    # U+267C's second tryte is a line's end, so its first ends a line.
    _, fs = edit(shell, "vi t\reeex:wq\r", {"t": pairs("a\u267cbcd ef\n")})
    assert fs.read_trytes("t") == pairs("a\u267cbcd e\n")


def test_a_line_number_has_no_sign(shell):
    out, fs = edit(shell, "vi notes\r2j:-5\rx:wq\r", notes=NOTES)
    assert "Not an editor command: -5" in out
    assert fs.read("notes") == "one\ntwo\nhree\n"


def test_a_line_number_too_long(shell):
    out, _ = edit(shell, "vi notes\r:9999999999\r:q!\r", notes=NOTES)
    assert "Not an editor command: 9999999999" in out


def test_leaving_a_search_shows_no_old_message(shell):
    out, _ = edit(shell, "vi notes\r/zzz\r/\x7f", notes=NOTES)
    assert "Pattern not found" not in last_screen(out)[-1]


def test_a_character_past_9841_is_a_letter(shell):
    # Its second tryte is a blank's code (U+2692), or a tab's (U+267B).
    text = "a\u2692b c\na\u267bb c\n"
    _, fs = edit(shell, "vi t\rdwjdw:wq\r", {"t": pairs(text)})
    assert fs.read_trytes("t") == pairs("c\nc\n")


LINES = "".join(f"{n}x\n" for n in range(1, 61))


def lines_without(*cut: int) -> str:
    """LINES with the first character of the lines cut taken off."""
    return "".join(s[n in cut :] for n, s in enumerate(LINES.splitlines(True), 1))


# A file, keys, and the file after them and :wq. The Rust vi gave the same.
COMMANDS = [
    # Counts, and 0 as a motion.
    ("abcdefghijklmnop\n", "12x", "mnop\n"),
    ("abcdefghijklmnop\n", "2d3l", "ghijklmnop\n"),
    ("ab cd\n", "w0x", "b cd\n"),
    # Words: a comma is one of its own, _ and digits belong to a word, an
    # empty line is one, and dw on a line's last keeps the break.
    ("a,b c\n", "dw", ",b c\n"),
    ("a_1 b\n", "dw", "b\n"),
    ("ab\ncd\n", "wx", "ab\nd\n"),
    ("ab\n\ncd\n", f"wiX{ESC}", "ab\nX\ncd\n"),
    ("ab\n\ncd\n", f"GbiX{ESC}", "ab\nX\ncd\n"),
    ("ab cd\nef\n", "wdw", "ab \nef\n"),
    ("a\n\n\nb\n", f"jwiX{ESC}", "a\n\nX\nb\n"),
    ("ab cd ef\n", "2ex", "ab c ef\n"),
    # $ keeps to the line's end, up and down.
    ("abc\na\nabcdef\n", "$jjx", "abc\na\nabcde\n"),
    ("a\n  b\nc\n", "+xG-x", "a\n \nc\n"),
    # Finding: ; after t goes past the character it stopped before.
    ("a,b,c,\n", "t,;x", "a,,c,\n"),
    ("a,b,c\n", "$T,;x", "a,,c\n"),
    ("((a)b)\n", "%x", "((a)b\n"),
    # Searches: N the other way, ^, and round to the cursor's own line.
    ("ab\nx\nab\nab\n", "/ab\rNx", "b\nx\nab\nab\n"),
    ("ab\nx\nab\nab\n", "G?ab\rnx", "b\nx\nab\nab\n"),
    ("ab\nab\nab\n", "j/ab\r?ab\rnx", "b\nab\nab\n"),
    ("xa\na\n", "/^a\rx", "xa\n\n"),
    ("ab x\n", "$/ab\rx", "b x\n"),
    ("ab\n", ":\x7fx", "b\n"),
    ("ab\nab\nab\n", ":2\rx", "ab\nb\nab\n"),
    # Changes, and where they leave the cursor.
    ("abc\n", f"2rXiY{ESC}", "XYXc\n"),
    ("abc\n", "rXl.", "XXc\n"),
    ("a,Bc\n", "3~", "A,bc\n"),
    ("a\nb\nc\nd\n", "3J", "a b c\nd\n"),
    ("a\n\nb\n", "J", "a\nb\n"),
    ("a\n  b\n", f"JiX{ESC}", "aX b\n"),
    ("a\nb\n", f"2ddiZ{ESC}", "Z\n"),
    ("a b\nc\n", "yywyw0P", "ba b\nc\n"),
    ("ab cd\n", f"ywPiX{ESC}", "abX ab cd\n"),
    ("ab\ncd\nef\n", f"ld/d\rpiX{ESC}", "adXb\nc\nef\n"),
    ("  ab\n", f"$IX{ESC}", "  Xab\n"),
    # Undo: a change after u leaves nothing to redo, and 50 are kept.
    ("a\nb\nc\n", "xujx\x12", "a\n\nc\n"),
    ("a" * 60 + "\n", "x" * 51 + "u" * 51, "a" * 59 + "\n"),
    # Keys with a sequence, in normal mode and while inserting: Delete
    # does not join lines.
    ("abc\n", f"{ESC}[C{ESC}[3~{ESC}[H{ESC}[3~", "c\n"),
    ("ab\ncd\n", f"i{ESC}[3~{ESC}A{ESC}[3~{ESC}", "b\ncd\n"),
    ("ab\n", f"i\t{ESC}", "\tab\n"),
    # By a screen of 23 lines less two, and by half of one.
    (LINES, f"\x06x{ESC}[6~x", lines_without(22, 43)),
    (LINES, f"G\x02x{ESC}[5~x", lines_without(23, 39)),
    (LINES, "\x04xG\x15x", lines_without(12, 49)),
    # A last line without a newline gets one.
    ("ab\ncd", "x", "b\ncd\n"),
]


def test_commands(shell):
    typed = "".join(f"vi f{n}\r{c[1]}:wq\r" for n, c in enumerate(COMMANDS))
    texts = {f"f{n}": c[0] for n, c in enumerate(COMMANDS)}
    _, fs = edit(shell, typed, **texts)
    for n, (_, keys, want) in enumerate(COMMANDS):
        assert fs.read(f"f{n}") == want, keys


def test_what_counts_as_a_change(shell):
    # Undoing past a :w is one, as is redoing; a :w to another name does
    # not save the file; and :x with nothing changed writes nothing.
    out, fs = edit(
        shell,
        "vi a\rx:w\ru:q\r:wq\rvi b\rx:w\ru:w\r\x12:q\r:wq\r"
        "vi c\rx:w d\r:q\r:wq\rvi e\r:x\r",
        a="ab\n",
        b="ab\n",
        c="ab\n",
        e="ab\n",
    )
    refused = [
        s.count("No write since last change") > 0 for s in out.split("$ vi ")[1:]
    ]
    assert refused == [True, True, True, False]
    assert '"e" 1L, 3B written' not in out
    assert [fs.read(n) for n in "abcde"] == ["ab\n", "b\n", "b\n", "b\n", "ab\n"]


def test_ctrl_c_ends_an_insert(shell):
    # The console server holds 81 keys nobody has read: past them, Ctrl-C
    # comes once vi has the console, and not to the shell's child.
    out, fs = edit(shell, "vi notes\r" + "l" * 100 + "0iXY\x03x:wq\r", notes=NOTES)
    assert vi_exit(out) == 0
    assert fs.read("notes") == "Xone\ntwo\nthree\n"


def test_an_empty_text_is_an_empty_file(shell):
    out, fs = edit(shell, "vi new\r:wq\r")
    assert '"new" 1L, 0B written' in out
    assert fs.read("new") == ""


def test_a_tab_reaches_to_the_next_column_of_eight(shell):
    out, _ = edit(shell, "vi t\r:q!\r", t="ab\tc\n\td\n")
    assert last_screen(out)[:3] == ["ab      c", "        d", "~"]


def test_a_search_round_to_its_own_line_says_so(shell):
    out, _ = edit(shell, "vi t\r$/ab\r:q!\r", t="ab x\n")
    assert "search hit BOTTOM, continuing at TOP" in out


def test_the_screen_follows_the_cursor(shell):
    out, _ = edit(shell, "vi t\rG:q!\r", t=LINES)
    assert last_screen(out)[:23] == LINES.splitlines()[37:]


def test_usage(shell):
    out, _ = edit(shell, "vi a b\r")
    assert "$ vi a b\nusage: vi [FILE]\n" in out
    assert vi_exit(out) == 2
