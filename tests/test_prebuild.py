"""The programs a run builds before its workers start (tests/conftest.py):
every one a test would otherwise build in its own timing, built in
parallel."""

import pytest

from tests import kernel
from tools import fs


def test_the_tests_own_programs_are_every_source_beside_them():
    found = {p.name for p in kernel.own_sources()}
    assert {"rcrypto.rs", "rrandom.rs", "dnsd.tc", "crash.s"} <= found
    assert found == {
        p.name
        for p in kernel.ROOT.joinpath("tests").iterdir()
        if p.suffix in (".s", ".tc", ".rs")
    }


def test_the_programs_that_take_longest_start_first():
    quick = kernel.ROOT / "tests" / "crash.s"
    crypto = kernel.ROOT / "tests" / "rcrypto.rs"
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


def test_a_program_that_does_not_build_stops_the_run(monkeypatch, tmp_path):
    monkeypatch.setattr(fs, "CACHE", tmp_path / "cache")

    def fail(_):
        raise fs.FsError("no such program")

    monkeypatch.setattr(fs, "assemble", fail)
    with pytest.raises(fs.FsError):
        kernel.prebuild([kernel.ROOT / "tests" / "crash.s"], 1)
