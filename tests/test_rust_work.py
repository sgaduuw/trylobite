"""Where Rust programs are built (tools/fs.py): a directory for each
checkout, so that two checkouts of the repository (agents' worktrees) on
one machine do not build each other's sources, or pick up each other's IR."""

import fcntl
import os
import time

import pytest

from tools import fs


def test_two_checkouts_build_in_different_directories(tmp_path, monkeypatch):
    monkeypatch.delenv("TRYLOBITE_RUST_DIR", raising=False)
    monkeypatch.setattr(fs, "ROOT", tmp_path / "one")
    one = fs.rust_work_dir("gw1")
    monkeypatch.setattr(fs, "ROOT", tmp_path / "two")
    two = fs.rust_work_dir("gw1")
    assert one != two
    assert one.name.endswith("-gw1") and two.name.endswith("-gw1")
    assert fs.rust_work_dir("gw2") != two  # and slots differ in each


def test_a_checkouts_directory_is_the_same_each_time(tmp_path, monkeypatch):
    monkeypatch.setattr(fs, "ROOT", tmp_path / "one")
    assert fs.rust_work_dir() == fs.rust_work_dir()


def test_the_environment_names_the_directory(tmp_path, monkeypatch):
    monkeypatch.setenv("TRYLOBITE_RUST_DIR", str(tmp_path / "mine"))
    assert fs.rust_dir() == tmp_path / "mine"


def test_ir_of_another_build_is_not_picked(tmp_path):
    """Only the IR of the hash cargo named for a crate: not another
    build's of the same name, which has other settings."""
    (tmp_path / "deps").mkdir()
    (tmp_path / "deps" / "core-bbbb.ll").write_text("other build")
    assert fs.find_ir(tmp_path, "core", {"core": "aaaa"}) is None
    ours = tmp_path / "build" / "core-aaaa.ll"
    ours.parent.mkdir()
    ours.write_text("ours")
    assert fs.find_ir(tmp_path, "core", {"core": "aaaa"}) == ours


def test_the_program_has_no_hash_so_only_ir_written_by_this_build_counts(tmp_path):
    old = tmp_path / "deps" / "tool-1111.ll"
    old.parent.mkdir()
    old.write_text("from before")
    os.utime(old, (1000, 1000))
    started = time.time() - 1
    assert fs.find_ir(tmp_path, "tool", {}, started) is None  # stale: not ours
    new = tmp_path / "deps" / "tool-2222.ll"
    new.write_text("this build's")
    assert fs.find_ir(tmp_path, "tool", {}, started) == new


def test_a_build_holds_its_directory_against_another(tmp_path, monkeypatch):
    monkeypatch.setenv("TRYLOBITE_RUST_DIR", str(tmp_path))
    with (
        fs.rust_lock(),
        (tmp_path / ".lock").open("w") as other,
        pytest.raises(BlockingIOError),
    ):
        fcntl.flock(other, fcntl.LOCK_EX | fcntl.LOCK_NB)
    with (tmp_path / ".lock").open("w") as other:
        fcntl.flock(other, fcntl.LOCK_EX | fcntl.LOCK_NB)  # free again
