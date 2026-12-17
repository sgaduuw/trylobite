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


def test_rounds_keep_their_step_bound():
    # The bound is rounds' guard against a hang.
    assert value(run([]), "--max-steps") == "10000000000"


def test_threads_have_no_step_bound():
    # detrytus refuses --max-steps with --threads: there are no rounds to
    # count, and a wall-clock timeout takes the bound's place.
    assert "--max-steps" not in run(["--threads"])
    assert "--max-steps" not in run(["--threads", "--harts", "3", "--no-jit"])


def test_detrytus_flags_pass_through_once():
    argv = run(["--threads", "--harts", "3", "--no-jit", "--device-latency", "none"])
    assert value(argv, "--harts") == "3"
    assert value(argv, "--device-latency") == "none"
    assert argv.count("--threads") == 1
    assert argv.count("--no-jit") == 1


def test_a_given_ram_size_wins():
    assert value(run([]), "--ram-pages") == "6561"
    assert value(run(["--ram-pages", "2187"]), "--ram-pages") == "2187"


ROUNDS_STATS = "\ndetrytus: 153276289 steps, exit 0\n"
THREADS_STATS = "\ndetrytus: 12.345 s, exit 0, instret 0:700000000 -1:30000000\n"
COMPILED_STATS = (
    "\ndetrytus: 12.345 s, exit 0, instret 0:700000000 -1:30000000, "
    "compiled 0:690000000 -1:1000\n"
)


def test_a_rounds_stats_line_gives_steps():
    got = benchmark.measure(ROUNDS_STATS)
    assert got is not None
    assert (got.unit, got.count) == ("steps", 153_276_289)
    assert got.instret == {} and got.compiled == {} and got.wall is None


def test_a_threads_stats_line_gives_wall_and_instret_by_hart():
    got = benchmark.measure(THREADS_STATS)
    assert got is not None
    assert got.unit == "instructions retired"
    assert got.count == 730_000_000
    assert got.wall == 12.345
    assert got.instret == {0: 700_000_000, -1: 30_000_000}
    assert got.compiled == {}


def test_a_threads_stats_line_may_count_compiled_instructions():
    got = benchmark.measure(COMPILED_STATS)
    assert got is not None
    assert got.count == 730_000_000
    assert got.instret == {0: 700_000_000, -1: 30_000_000}
    assert got.compiled == {0: 690_000_000, -1: 1000}


def test_an_unknown_extra_field_is_ignored():
    got = benchmark.measure(
        "\ndetrytus: 1.500 s, exit 0, instret 0:10 1:20, wibble 0:5 1:6\n"
    )
    assert got is not None and got.instret == {0: 10, 1: 20}


def test_no_stats_line_gives_nothing():
    assert benchmark.measure("detrytus: boom\n") is None


def test_the_rounds_report_is_unchanged():
    # People compare against this line, byte for byte.
    got = benchmark.measure(ROUNDS_STATS)
    assert got is not None
    assert benchmark.report(got, 19.9) == [
        "153,276,289 steps in 19.9 s: 7.7 million steps a second"
    ]


def test_the_threads_report_names_the_unit_the_harts_and_the_wall():
    got = benchmark.measure(COMPILED_STATS)
    assert got is not None
    assert benchmark.report(got, 13.0) == [
        "730,000,000 instructions retired in 13.0 s: 56.2 million a second"
        " (detrytus: 12.345 s)",
        "  per hart: 0:700,000,000 -1:30,000,000",
        "  compiled: 0:690,000,000 -1:1,000",
    ]
