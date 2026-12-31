"""tryst/trystd's thread and sync, from inside: tests/tstthreads.tst starts
threads at its root `thread`, guards a count with a sync::RawLock, and
says what it got. Every test runs on 1 and 3 harts (conftest)."""

import pytest

from tests.kernel import ROOT, assemble_file, bin_disk
from tests.test_tryst_programs import said

PROGRAM = ROOT / "tests" / "tstthreads.tst"


@pytest.fixture(scope="module")
def shell():
    return assemble_file(ROOT / "shell.s")


@pytest.fixture(scope="module")
def on():
    return bin_disk(programs=(PROGRAM,))


def output(shell, on, line: str) -> str:
    out = said(shell, line + "\n", on, max_steps=60_000_000)
    assert out.startswith(f"$ {line}\n") and out.endswith("$ \n"), out
    return out[len(line) + 3 : -3]


def test_threads_under_the_lock_lose_no_adds(shell, on):
    # Four threads, 40 adds each, every add a read, a wait and a write
    # under the lock: all 160 count, and some found it taken, on one hart
    # too (a tick inside the wait), else the lock was never tested. The
    # codes are each thread's argument plus 1, so join gives each its own.
    out = output(shell, on, "tstthreads count 4 40")
    assert out == "count 160 codes 10 contended true\n"


def test_one_thread_counts_alone(shell, on):
    assert (
        output(shell, on, "tstthreads count 1 5") == "count 5 codes 1 contended false\n"
    )


def test_a_thread_waiting_for_the_lock_sleeps_in_the_kernel(shell, on):
    # The first thread holds the lock while it looks: the second is seen
    # asleep on the lock's word, then takes it once let go, and ends.
    assert output(shell, on, "tstthreads sleeps") == "asleep true code 7\n"


def test_try_lock_takes_only_a_free_lock_and_join_refuses_the_caller(shell, on):
    assert output(shell, on, "tstthreads tries") == "true false true true\n"


def test_notify_all_wakes_every_thread_that_waits(shell, on):
    # Four threads count themselves in under a Mutex and wait on one
    # Condvar; one notify_all lets all four end, 200 to 203. One that
    # stayed asleep would leave the join, and the test, waiting.
    assert output(shell, on, "tstthreads all") == "codes 806\n"
