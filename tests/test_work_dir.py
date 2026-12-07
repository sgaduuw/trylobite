"""A test run leaves no work directory of tests/kernel.py behind in the
temporary directory: not when it passes, not when a test fails, not
with xdist's workers, not from a process a test starts that imports
tests/kernel.py too (as the processes of the prebuild pool, which may
exit without running atexit), and not when it is interrupted (Ctrl-C).
The Rust work directories (tools/toolchain.py) are kept between runs on
purpose and are not counted."""

import os
import re
import signal
import subprocess
import sys
import time

from tests import kernel

ROOT = kernel.ROOT

# A guard against a hang, not a measure of speed: each test waits for a
# child pytest to finish, or to make `waiting`, and gives up only if it
# does not. Starting pytest and its workers takes under 2 s on an idle
# machine, but 43 to 94 s with 4 to 6 times as many busy processes as
# cores (measured with busy loops, harsher than a suite plus one more
# checkout). 300 s is 3 times the worst of those; a bigger load would
# need a bigger number.
HANG_LIMIT = 300

# A run's tests: each makes a disk in the work directory, one fails, one
# has a process of its own import tests/kernel.py and do the same, and one
# builds on the prebuild pool, whose processes import it too.
TESTS = """
import multiprocessing
from tests import kernel
from tools import fs

def make_disk():
    kernel.new_disk().write_bytes(b"disk")

def test_passes():
    make_disk()

def test_fails():
    make_disk()
    assert False

def test_from_a_process_of_its_own():
    p = multiprocessing.get_context("spawn").Process(target=make_disk)
    p.start()
    p.join()
    assert p.exitcode == 0

def test_prebuild_pool(tmp_path, monkeypatch):
    monkeypatch.setattr(fs, "CACHE", tmp_path / "cache")
    kernel.prebuild([kernel.ROOT / "tests" / "crash.s"], 2)
"""

# A test that waits, after making its disk, to be interrupted.
WAITS = """
import pathlib, time
from tests import kernel

def test_waits():
    kernel.new_disk().write_bytes(b"disk")
    pathlib.Path(__file__).with_name("waiting").touch()
    time.sleep(60)
"""


def pytest_run(tmp_path, source: str, *options: str) -> subprocess.Popen:
    """Start pytest on source's tests, without tests/conftest.py, with
    tmp_path/tmp as the temporary directory."""
    (tmp_path / "tmp").mkdir()
    test = tmp_path / "test_run.py"
    test.write_text(source)
    env = {k: v for k, v in os.environ.items() if not k.startswith("_TRYLOBITE_WORK")}
    env |= {"TMPDIR": str(tmp_path / "tmp"), "PYTHONPATH": str(ROOT)}
    return subprocess.Popen(
        [
            sys.executable,
            "-m",
            "pytest",
            "--noconftest",
            "-p",
            "no:cacheprovider",
            *options,
            str(test),
        ],
        cwd=tmp_path,
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        start_new_session=True,  # its own group, for a Ctrl-C to all of it
    )


def left(tmp_path) -> list[str]:
    """The work directories (tempfile.mkdtemp's names) in tmp_path/tmp."""
    names = [p.name for p in (tmp_path / "tmp").iterdir()]
    return sorted(n for n in names if re.fullmatch(r"trylobite-[a-z0-9_]{8}", n))


def test_a_run_with_a_failure_leaves_no_work_directory(tmp_path):
    run = pytest_run(tmp_path, TESTS)
    out, _ = run.communicate(timeout=HANG_LIMIT)
    assert "1 failed, 3 passed" in out, out
    assert left(tmp_path) == []


def test_a_parallel_run_leaves_no_work_directory(tmp_path):
    run = pytest_run(tmp_path, TESTS, "-n", "2")
    out, _ = run.communicate(timeout=HANG_LIMIT)
    assert "3 passed" in out and "1 failed" in out, out
    assert left(tmp_path) == []


def test_an_interrupted_run_leaves_no_work_directory(tmp_path):
    run = pytest_run(tmp_path, WAITS, "-n", "2")
    deadline = time.monotonic() + HANG_LIMIT
    while not (tmp_path / "waiting").exists():
        assert run.poll() is None, run.stdout.read()
        assert time.monotonic() < deadline, (
            f"hang guard: the child never reached its waiting test in {HANG_LIMIT} s"
        )
        time.sleep(0.1)
    os.killpg(run.pid, signal.SIGINT)  # as a terminal's Ctrl-C does
    out, _ = run.communicate(timeout=HANG_LIMIT)
    assert "KeyboardInterrupt" in out, out
    assert left(tmp_path) == []
