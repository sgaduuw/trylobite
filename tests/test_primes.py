"""bin/primes: the primes below a number, counted by threads that run on
several harts at once."""

import re

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk, run_image

USAGE = "usage: primes [N [T]]\nsh: exit 2\n"


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


def run(shell, typed: str):
    result = run_image(shell, input=typed, disk=bin_disk(), max_steps=60_000_000)
    assert result.exit_code == 0, result.console
    return result.harts, re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)


def test_threads_share_out_the_numbers(shell):
    # 430 primes below 3000. However many threads there are, each number
    # is one thread's, and 2, which is even, is nobody's.
    _, out = run(shell, "primes 3000 1\nprimes 3000\nprimes 3000 9\n")
    parts = out.split("$ primes")[1:]
    for part, threads in zip(parts, (1, 2, 9), strict=True):
        found = [int(n) for n in re.findall(r"^thread \d+: (\d+) primes$", part, re.M)]
        assert len(found) == threads
        assert sum(found) == 429
        assert "primes below 3000: 430\n" in part


def test_threads_run_on_several_harts(shell):
    # A thread's slice ends however often it makes calls, so on three harts
    # a preempted one may come back on the third.
    harts, out = run(shell, "primes 3000\n")
    used = int(re.search(r"^harts used: (\d+)$", out, re.M).group(1))
    assert min(harts, 2) <= used <= harts, out


def test_the_smallest_limits(shell):
    _, out = run(shell, "".join(f"primes {n}\n" for n in (1, 2, 3, 4)))
    assert re.findall(r"^primes below (\d+): (\d+)$", out, re.M) == [
        ("1", "0"),
        ("2", "0"),
        ("3", "1"),
        ("4", "2"),
    ]


def test_what_is_no_number_of_primes_or_threads_is_refused(shell):
    bad = ("0", "x", "1000000000001", "10 0", "10 10", "10 2 3")
    _, out = run(shell, "".join(f"primes {a}\n" for a in bad))
    assert out.count(USAGE) == len(bad)
