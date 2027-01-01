"""The programs a run builds before its workers start (tests/conftest.py):
every one a test would otherwise build in its own timing, built in
parallel."""

import os
import queue

import pytest

from tests import kernel
from tools import fs


def test_the_tests_own_programs_are_every_source_beside_them():
    found = {p.name for p in kernel.own_sources()}
    assert {"tstcrypto.tst", "tstrandom.tst", "dnsd.tc", "crash.s"} <= found
    assert found == {
        p.name
        for p in kernel.ROOT.joinpath("tests").iterdir()
        if p.suffix in fs.PROGRAM_SUFFIXES
    }


def test_the_programs_that_take_longest_start_first():
    quick = kernel.ROOT / "tests" / "crash.s"
    crypto = kernel.ROOT / "tests" / "tstcrypto.tst"
    assert kernel.heaviest_first([quick, crypto]) == [crypto, quick]


@pytest.mark.parametrize("jobs", [1, 2])
def test_prebuilt_programs_are_in_the_cache_whole(jobs, tmp_path, monkeypatch):
    monkeypatch.setattr(fs, "CACHE", tmp_path / "cache")
    source = kernel.ROOT / "tests" / "crash.s"
    expected = fs.program_file(fs.assemble(source))  # not through the cache
    kernel.prebuild([source], jobs)
    kept = list((tmp_path / "cache" / "programs").iterdir())
    assert [p.suffix for p in kept] == [".json"]  # no half-written file left

    def refuse(_):
        raise AssertionError("built again")

    monkeypatch.setattr(fs, "assemble", refuse)
    assert kernel.built(source) == expected


def test_each_pool_process_builds_in_a_rust_directory_of_its_own(monkeypatch):
    slots = queue.SimpleQueue()
    for slot in range(3):
        slots.put(slot)
    found = []
    for _ in range(3):
        monkeypatch.delenv("TRYLOBITE_RUST_DIR", raising=False)
        kernel._claim_slot(slots, str(fs.CACHE))
        found.append(os.environ["TRYLOBITE_RUST_DIR"])
    monkeypatch.delenv("TRYLOBITE_RUST_DIR")
    assert len(set(found)) == 3
    assert all(f.startswith(str(fs.rust_work_dir())) for f in found)


def test_no_more_processes_than_the_cap_are_started(monkeypatch, tmp_path):
    monkeypatch.setattr(fs, "CACHE", tmp_path / "cache")
    started = []

    class Pool(kernel.ProcessPoolExecutor):
        def __init__(self, jobs, **kwargs):
            started.append(jobs)
            super().__init__(jobs, **kwargs)

    monkeypatch.setattr(kernel, "ProcessPoolExecutor", Pool)
    kernel.prebuild([kernel.ROOT / "tests" / "crash.s"], 64)
    assert started == [kernel.PREBUILD_MAX_JOBS]


@pytest.mark.parametrize("jobs", [1, 2])
def test_a_program_that_does_not_build_stops_the_run_on_any_pool(
    jobs, tmp_path, monkeypatch
):
    monkeypatch.setattr(fs, "CACHE", tmp_path / "cache")
    with pytest.raises(fs.FsError):
        # A file that exists, but is a server's source, not a program's: it
        # does not assemble on its own.
        kernel.prebuild([kernel.ROOT / "servers" / "diskd" / "diskd.s"], jobs)


def test_a_program_that_does_not_build_stops_the_run(monkeypatch, tmp_path):
    monkeypatch.setattr(fs, "CACHE", tmp_path / "cache")

    def fail(_):
        raise fs.FsError("no such program")

    monkeypatch.setattr(fs, "assemble", fail)
    with pytest.raises(fs.FsError):
        kernel.prebuild([kernel.ROOT / "tests" / "crash.s"], 1)
