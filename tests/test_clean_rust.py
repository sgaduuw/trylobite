"""tools/clean-rust removes a checkout's Rust build directories, and only
its own (they are 1.9 GB each checkout, and nothing else removes them)."""

import os
import subprocess
import tempfile

from tools import fs, toolchain


def make(root, kind, slot=""):
    where = toolchain.work_dir(kind, slot, root)
    where.mkdir(parents=True)
    (where / "file").write_text("x")
    return where


def test_a_checkouts_directories_are_every_kind_and_slot_of_its_own(
    tmp_path, monkeypatch
):
    monkeypatch.setattr(tempfile, "tempdir", str(tmp_path))
    mine, other = tmp_path / "mine", tmp_path / "other"
    ours = {
        make(mine, "rust"),
        make(mine, "rust", "gw0"),
        make(mine, "rust", "build3"),
        make(mine, "kernel"),
        make(mine, "fsd"),
    }
    theirs = {make(other, "rust"), make(other, "kernel", "gw1")}
    (tmp_path / f"trylobite-rust-{os.getuid()}").mkdir()  # the old, undigested one
    (tmp_path / "unrelated").mkdir()
    assert set(toolchain.checkout_dirs(mine)) == ours
    assert not set(toolchain.checkout_dirs(mine)) & theirs


def test_clean_rust_removes_only_this_checkouts_directories(tmp_path, monkeypatch):
    monkeypatch.setattr(tempfile, "tempdir", str(tmp_path))
    mine = [make(fs.ROOT, "rust", "gw0"), make(fs.ROOT, "kernel")]
    other = make(tmp_path / "elsewhere", "rust")
    done = subprocess.run(
        [str(fs.ROOT / "tools" / "clean-rust")],
        env={**os.environ, "TMPDIR": str(tmp_path)},
        capture_output=True,
        text=True,
    )
    assert done.returncode == 0, done.stderr
    assert not any(d.exists() for d in mine)
    assert other.exists()
    assert all(str(d) in done.stdout for d in mine)
