"""What tests/conftest.py gives a parallel run's workers."""

import os

import pytest

from tools import fs, subset


def test_a_worker_runs_the_tryfs_the_first_process_built():
    """A worker never runs cargo for tools/rust/tryfs: even with nothing
    to rebuild, cargo removes target/release/tryfs and links it again, and
    another worker running the tool in that gap finds no file."""
    if not os.environ.get("PYTEST_XDIST_WORKER"):
        pytest.skip("only a worker of pytest -n is given $TRYFS")
    given = os.environ.get("TRYFS")
    assert given
    assert fs.tryfs_binary() == given


def test_a_worker_runs_the_rust_subset_the_first_process_built(monkeypatch):
    """A worker never runs cargo for tools/rust/subset; tests/conftest.py says why."""
    if not os.environ.get("PYTEST_XDIST_WORKER"):
        pytest.skip("only a worker of pytest -n is given $RUST_SUBSET")
    given = os.environ.get("RUST_SUBSET")
    assert given
    monkeypatch.setattr(subset, "_binary", [])
    monkeypatch.setattr(subset.shutil, "which", lambda _name: None)  # no cargo here
    assert subset.checker_binary() == given
