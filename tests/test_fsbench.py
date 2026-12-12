"""make fsbench's runs: the same inputs every time, so the same steps."""

from __future__ import annotations

from pathlib import Path

from tools import fsbench


def run(options: list[str]) -> list[str]:
    return fsbench.run_args("detrytus", Path("made.img"), Path("in"), options)


def value(argv: list[str], flag: str) -> str:
    assert argv.count(flag) == 1, argv
    return argv[argv.index(flag) + 1]


def test_a_run_fixes_its_entropy_clock_harts_and_translation():
    # Without them the machine reads the host's random source and clock,
    # and on more harts, or with the JIT, the count moves from run to run.
    argv = run([])
    assert value(argv, "--seed") == str(fsbench.SEED)
    assert value(argv, "--clock") == str(fsbench.CLOCK)
    assert value(argv, "--harts") == "1"
    assert "--no-jit" in argv


def test_options_given_win():
    argv = run(["--harts", "3", "--seed", "7", "--clock", "1"])
    assert value(argv, "--seed") == "7"
    assert value(argv, "--clock") == "1"
    assert value(argv, "--harts") == "3"
