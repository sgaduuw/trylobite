"""Programs in Rust (bin/*/main.rs), built by tools/fs.py with cargo and
`detrytus ll` (docs/rust.md), running in the shell."""

import re
from fractions import Fraction

import pytest

from tests import ternary_float as tf
from tests.kernel import ROOT, assemble_file, bin_disk, run_image
from tools.fs import Filesystem


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def said(shell, typed: str, max_steps: int = 8_000_000) -> str:
    result = run_image(shell, input=typed, disk=bin_disk(), max_steps=max_steps)
    assert result.exit_code == 0, result.console
    return re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)


def test_factorials_in_rust(shell):
    out = said(shell, "rfact 5\nrfact\nrfact 26\n")
    assert out.startswith(
        "$ rfact 5\n"
        " 1! =                                       1\n"
        " 2! =                                       2\n"
        " 3! =                                       6\n"
        " 4! =                                      24\n"
        " 5! =                                     120\n"
        "$ rfact\n"
    )
    assert "20! =                     2432902008176640000\n" in out
    assert out.endswith(
        "$ rfact 26\nusage: rfact [N], N from 1 to 25\nsh: exit 1\n$ \n"
    )


def test_factorials_past_64_bits_in_a_double_word(shell):
    # About 8.6 million steps: a double word's arithmetic and decimal
    # digits are slower than u128's were (#223; the translator's, #112).
    out = said(shell, "rfact 25\n", max_steps=20_000_000)
    assert "21! =                    51090942171709440000\n" in out
    assert "25! =              15511210043330985984000000\n" in out
    assert out.endswith("25! =              15511210043330985984000000\n$ \n")


def mandelbrot(cols: int = 40, rows: int = 13, steps: int = 24) -> list[str]:
    """bin/rmandel/main.rs's picture in tests/ternary_float.py's model of
    the machine's floats, operation for operation, each rounded as the
    instruction rounds it."""

    def tenths(n: int) -> int:
        return tf.div(tf.of(n), tf.of(10))

    def escape(cr: int, ci: int) -> int:
        two, four, zr, zi = tf.of(2), tf.of(4), 0, 0
        for n in range(steps):
            rr, ii = tf.mul(zr, zr), tf.mul(zi, zi)
            if tf.flt(four, tf.add(rr, ii)) > 0:
                return n
            zi = tf.add(tf.mul(tf.mul(two, zr), zi), ci)
            zr = tf.add(tf.sub(rr, ii), cr)
        return steps

    shades = " .:-=+*%#@"
    picture = []
    for row in range(rows):
        ci = tf.sub(tenths(12), tf.div(tf.mul(tenths(24), tf.of(row)), tf.of(rows - 1)))
        line = ""
        for col in range(cols):
            scaled = tf.div(tf.mul(tenths(28), tf.of(col)), tf.of(cols - 1))
            n = escape(tf.add(tf.sub(0, tenths(21)), scaled), ci)
            line += "@" if n == steps else shades[min(n * 9 // steps, 8)]
        picture.append(line)
    return picture


def test_mandelbrot_in_floating_point(shell):
    picture = mandelbrot()
    out = said(shell, "rmandel\n", max_steps=60_000_000)
    assert out == "$ rmandel\n" + "".join(f"{line}\n" for line in picture) + "$ \n"


def test_mandelbrot_uses_the_machines_floats():
    """The picture is the same in f32 (it was, on the coprocessor), so it
    alone does not show which floats drew it: the translation does."""
    from tests.test_trynum import instructions

    ops = instructions(ROOT / "bin" / "rmandel" / "main.rs")
    assert {"fadd", "fsub", "fmul", "fdiv", "flt", "fcvt.f.i"} <= ops


def newton_sqrt(k: int) -> int:
    """bin/rsqrt/main.rs's square root of k, step for step, in
    tests/ternary_float.py's model of the machine's floats."""
    x = r = tf.of(k)
    while tf.fle(r, step := tf.div(tf.add(r, tf.div(x, r)), tf.of(2))) < 0:
        r = step
    return r


def test_floats_print_with_braces(shell):
    # Each root as Float::write_decimal writes it: the shortest decimal
    # that reads back as the same float.
    lines = [f"sqrt({k}) = {tf.shortest(newton_sqrt(k))}\n" for k in range(1, 100)]
    out = said(shell, "rsqrt 99\nrsqrt\nrsqrt 100\n", max_steps=40_000_000)
    assert out == (
        "$ rsqrt 99\n"
        + "".join(lines)
        + "$ rsqrt\n"
        + "".join(lines[:10])
        + "$ rsqrt 100\nusage: rsqrt [N], N from 1 to 99\nsh: exit 1\n$ \n"
    )
    # And each, read back, is the float Newton's method ended on.
    for line in lines:
        k, text = re.fullmatch(r"sqrt\((\d+)\) = (\S+)\n", line).groups()
        assert tf.round_float(Fraction(text)) == newton_sqrt(int(k))


def test_sort_in_rust_on_the_heap(shell):
    # Vec<u8>, Vec<String> and core's sort, with memory from brk
    # (trystd's heap). 600 lines take the heap past a page.
    fruit = "pear\napple\nfig\napple\n"
    words = [f"line {(k * 7919) % 1000}" for k in range(600)]
    on = bin_disk(126, fruit=fruit, many="".join(f"{w}\n" for w in words))
    result = run_image(
        shell,
        input="rsort < fruit\nrsort -r -u < fruit\nrsort -x\nrsort < many > sorted\n",
        disk=on,
        max_steps=200_000_000,
    )
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    assert out == (
        "$ rsort < fruit\napple\napple\nfig\npear\n"
        "$ rsort -r -u < fruit\npear\nfig\napple\n"
        "$ rsort -x\nusage: rsort [-r] [-u]\nsh: exit 1\n"
        "$ rsort < many > sorted\n$ \n"
    )
    assert Filesystem.load(on[0]).read("sorted") == "".join(
        f"{w}\n" for w in sorted(words)
    )
