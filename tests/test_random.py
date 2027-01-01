"""The kernel's entropy pool (docs/kernel.md, Random numbers), from a
program drawing on it (tests/tstrandom.tst): with the entropy source seeded,
the clock fixed and the same disk, runs repeat exactly; otherwise they do
not; the interrupts a run takes change what it draws; and the bytes look
like random ones."""

import re
import shutil

import pytest

from tests.kernel import (
    EXIT,
    GETC,
    ROOT,
    assemble_file,
    bin_disk,
    build,
    debug_session,
    run_image,
)

TSTRANDOM = ROOT / "tests" / "tstrandom.tst"
CLOCK = 1_800_000_000  # a fixed time of day, so that runs repeat


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


@pytest.fixture(scope="module")
def disk():
    return bin_disk(programs=(TSTRANDOM,))


def draws(shell, disk, tmp_path_factory, seed=None, typed="x"):
    # A fresh copy of the disk each time: a run writes to it, and another
    # disk would be other disk interrupts at other times.
    path, blocks = disk
    copy = tmp_path_factory.mktemp("disk") / "disk.img"
    shutil.copy(path, copy)
    result = run_image(
        shell,
        input=f"tstrandom\n{typed}\n",
        disk=(copy, blocks),
        max_steps=200_000_000,
        seed=seed,
        clock=CLOCK,
    )
    assert result.exit_code == 0, result.console
    got = dict(re.findall(r"^(\w+) ([0-9a-f]+)$", result.after_boot, re.MULTILINE))
    assert set(got) == {"first", "second", "many"}, result.after_boot
    return {name: bytes.fromhex(h) for name, h in got.items()}


def test_a_seeded_run_repeats(shell, disk, tmp_path_factory):
    one = draws(shell, disk, tmp_path_factory, seed=7)
    assert one == draws(shell, disk, tmp_path_factory, seed=7)


def test_another_seed_draws_other_bytes(shell, disk, tmp_path_factory):
    one = draws(shell, disk, tmp_path_factory, seed=7)
    two = draws(shell, disk, tmp_path_factory, seed=8)
    assert one["first"] != two["first"]


def test_without_a_seed_runs_differ(shell, disk, tmp_path_factory):
    # The entropy source is the host's /dev/urandom.
    one = draws(shell, disk, tmp_path_factory)
    two = draws(shell, disk, tmp_path_factory)
    assert one["first"] != two["first"]


def test_other_input_draws_other_bytes(shell, disk, tmp_path_factory):
    # The same seed and clock, so the same words from the entropy source;
    # but other keys typed, so other interrupts at other times, which the
    # reseeds take up: the draws are others. (That the interrupts
    # themselves go in is the next test's.)
    one = draws(shell, disk, tmp_path_factory, seed=7, typed="x")
    two = draws(shell, disk, tmp_path_factory, seed=7, typed="something longer")
    assert one["second"] != two["second"] and one["many"] != two["many"]


def test_the_bytes_look_random(shell, disk, tmp_path_factory):
    many = draws(shell, disk, tmp_path_factory, seed=7)["many"]
    ones = sum(bin(b).count("1") for b in many)
    # 8,192 bits, half of them 1 give or take some 45: well inside 5 sigma.
    assert abs(ones - 4096) < 230
    # Every byte value is about as common: none missing from 1,024 is
    # likely (each missing has a 1.8% chance), so ask for 200 of 256.
    assert len(set(many)) > 200
    # No 4-byte draw repeats.
    words = [many[i : i + 4] for i in range(0, len(many), 4)]
    assert len(set(words)) == len(words)


# Read characters until there are none, then exit.
READER = f"""
1:      {GETC}
        bgez  a0, 1b
        {EXIT}
"""


def test_a_key_pressed_goes_into_the_pool():
    # Nothing draws, so nothing reseeds: between two looks at the pool
    # only interrupts can change it, and keys typed in between bring some.
    image = build(READER, console=True)
    (pool,) = [n for n in image.symbols if n.endswith("6random4POOL")]
    look = f"xp {pool}+KOFF 60\n"
    wait = "step 300000\n"
    out = debug_session(image, f"{wait}{look}input abc\n{wait}{look}eof\ncontinue\n")
    words = re.findall(r"^ *-?\d+  +(-?\d+)  0t[-0+]{27}$", out, re.M)
    assert len(words) == 120, out
    before, after = words[:60], words[60:]
    assert before != after
