"""make benchmark's run: the same inputs every time, so the same steps."""

from __future__ import annotations

from pathlib import Path

from tools import benchmark


def run(options: list[str]) -> list[str]:
    return benchmark.run_args("detrytus", Path("bench.img"), Path("in"), options)


def value(argv: list[str], flag: str) -> str:
    assert argv.count(flag) == 1, argv
    return argv[argv.index(flag) + 1]


def test_the_run_fixes_its_entropy_and_its_clock():
    # Without them the machine reads the host's random source and clock,
    # and on three harts the step count moves from run to run.
    argv = run([])
    assert value(argv, "--seed") == str(benchmark.SEED)
    assert value(argv, "--clock") == str(benchmark.CLOCK)


def test_options_given_win():
    argv = run(["--harts", "3", "--seed", "7", "--clock", "1"])
    assert value(argv, "--seed") == "7"
    assert value(argv, "--clock") == "1"
    assert value(argv, "--harts") == "3"
