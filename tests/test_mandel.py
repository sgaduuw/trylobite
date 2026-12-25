"""bin/mandel, driven through the shell on a console of a known size
(detrytus --console-size), against its pictures in tests/ternary_float.py's
model of the machine's floats: operation for operation, each rounded as the
instruction rounds it. The model takes every step, so it also checks what
mandel knows of the set without taking them."""

import re
from functools import lru_cache

import pytest

from tests import ternary_float as tf
from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tools.fs import Filesystem

SIZE = (12, 40)  # rows, columns: 11 rows of picture and the status line
SHADES = " .:-=+*%#"
START = (tf.neg(tf.of(3, 4)), 0, tf.of(1, 20))  # the middle, a column's width


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def escape(cr: int, ci: int, most: int) -> int:
    two, four, zr, zi = tf.of(2), tf.of(4), 0, 0
    for n in range(most):
        rr, ii = tf.mul(zr, zr), tf.mul(zi, zi)
        if tf.flt(four, tf.add(rr, ii)) > 0:
            return n
        zi = tf.add(tf.mul(tf.mul(two, zr), zi), ci)
        zr = tf.add(tf.sub(rr, ii), cr)
    return most


def across(view, columns: int) -> int:
    return tf.add(view[0], tf.mul(tf.of(columns), view[2]))


def up(view, rows: int) -> int:
    return tf.add(view[1], tf.mul(tf.of(rows), tf.mul(tf.of(2), view[2])))


@lru_cache
def picture(view, most: int, rows: int = SIZE[0] - 1, cols: int = SIZE[1]):
    drawn = []
    for row in range(rows):
        ci = up(view, rows // 2 - row)
        steps = [escape(across(view, c - cols // 2), ci, most) for c in range(cols)]
        drawn.append("".join("@" if n == most else SHADES[n % 9] for n in steps))
    return drawn


def closer(view, right: int = 0, above: int = 0):
    """The view after a zoom with the cursor so far from the middle."""
    return across(view, right), up(view, above), tf.div(view[2], tf.of(3))


def run(shell, typed: str, size=SIZE, disk=None) -> str:
    result = run_image(
        shell,
        input=typed,
        disk=disk or bin_disk(),
        console_size=size,
        max_steps=100_000_000,
    )
    assert result.exit_code == 0, result.console
    return re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)


def screens(out: str) -> list[tuple[list[str], str, list[tuple[int, int]]]]:
    """Each screen drawn: its picture, its status, and where the cursor was
    put after it, (row, column) from 1."""
    page = out.split("\x1b[?1049h\x1b[2J")[1].split("\x1b[2J\x1b[H\x1b[?1049l")[0]
    shown = []
    for frame in page.split("\x1b[H")[1:]:
        text, after = frame.split("\x1b[K")
        *rows, status = text.split("\n")  # run reads CR LF as one newline
        at = [(int(r), int(c)) for r, c in re.findall(r"\x1b\[(\d+);(\d+)H", after)]
        assert re.sub(r"\x1b\[\d+;\d+H", "", after) == ""
        shown.append((rows, status, at))
    return shown


def test_the_first_picture(shell):
    out = run(shell, "mandel\rq")
    ((rows, status, at),) = screens(out)
    assert rows == picture(START, 27)
    assert status == "zoom 3^0, 27 steps  arrows move  + - zoom"[:39]
    assert at == [(6, 21)]
    assert out.endswith("\x1b[?1049l$ \n")


def test_zooming_in_on_the_point_under_the_cursor(shell):
    # Left 4 and up 2, as a terminal sends the arrows, and back out.
    out = run(shell, "mandel\r\x1b[D\x1b[D\x1bODh\x1b[Ak+-q")
    first, close, back = screens(out)
    assert first[2][-1] == (4, 17)
    view = closer(START, -4, 2)
    assert close[0] == picture(view, 54) and close[0] != first[0]
    assert close[1].startswith("zoom 3^1, 54 steps")
    assert close[2] == [(6, 21)]
    assert back[0] == picture((*view[:2], tf.mul(view[2], tf.of(3))), 27)


def test_enter_brings_the_point_to_the_middle_and_0_starts_again(shell):
    out = run(shell, "mandel\rlllljj\r0q")
    first, moved, again = screens(out)
    assert moved[0] == picture((across(START, 4), up(START, -2), START[2]), 27)
    assert moved[0] != first[0]
    assert again == (first[0], first[1], [(6, 21)])


def test_more_steps_and_fewer(shell):
    out = run(shell, "mandel\r[]]][q")
    shown = screens(out)
    tries = [int(re.search(r", (\d+) steps", s[1]).group(1)) for s in shown]
    assert tries == [27, 27, 81, 243, 243, 81]
    assert shown[2][0] == picture(START, 81) != shown[0][0]


def test_as_close_as_it_goes(shell):
    # At i, on the set's edge, where the floats' own rounding shows: a
    # column and two rows are 0.05 and 0.2. One zoom more does nothing.
    to_i = "l" * 15 + "k" * 5 + "\r" + "k" * 5
    shown = screens(run(shell, "mandel\r" + to_i + "+" * 16 + "q", (11, 31)))
    view = closer((across(START, 15), up(START, 5), START[2]), 0, 5)
    for _ in range(14):
        view = closer(view)
    closest = picture(view, 432, 10, 31)
    assert len({*"".join(closest)}) > 5  # not one shade all over
    assert shown[16][0] == closest
    assert shown[16][1] == "zoom 3^15, 432 steps  arrows mo"[:30]
    assert shown[17] == shown[16]


def test_the_cursor_stays_on_the_picture(shell):
    out = run(
        shell, "mandel\r" + "h" * 9 + "k" * 5 + "l" * 12 + "j" * 7 + "xq", (5, 10)
    )
    ((rows, _, at),) = screens(out)
    assert len(rows) == 4
    assert at[0] == (3, 6)
    assert at[9] == (3, 1) and at[14] == (1, 1)
    assert at[26] == (1, 10) and at[33] == (4, 10)
    assert at[34] == at[33]  # x does nothing


def test_without_the_console_the_first_picture_is_text(shell):
    on = bin_disk()
    out = run(shell, "mandel > whole\rmandel < whole | wc\rmandel x\r", disk=on)
    whole = "".join(f"{row}\n" for row in picture(START, 27, 24, 80))
    assert Filesystem.load(on[0]).read("whole") == whole
    assert "\x1b" not in out
    assert re.search(r"wc\n24 \d+ 1944\n", out)
    assert out.endswith("$ mandel x\nusage: mandel\nsh: exit 2\n$ \n")
