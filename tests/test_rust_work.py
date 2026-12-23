"""Where Rust programs are built (tools/fs.py): a directory for each
checkout, so that two checkouts of the repository (agents' worktrees) on
one machine do not build each other's sources, or pick up each other's IR."""

import contextlib
import fcntl
import json
import os
import threading
import time

import pytest

from tools import fs, toolchain
from tools import kernel as kernel_rust
from tools import server as server_rust

# The one server built from Rust (the file server is Tryst).
IPD = server_rust.SERVERS["ipd"]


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
    assert toolchain.find_ir(tmp_path, "core", {"core": "aaaa"}) is None
    ours = tmp_path / "build" / "core-aaaa.ll"
    ours.parent.mkdir()
    ours.write_text("ours")
    assert toolchain.find_ir(tmp_path, "core", {"core": "aaaa"}) == ours


def test_the_program_has_no_hash_so_only_ir_written_by_this_build_counts(tmp_path):
    old = tmp_path / "deps" / "tool-1111.ll"
    old.parent.mkdir()
    old.write_text("from before")
    os.utime(old, (1000, 1000))
    started = time.time() - 1
    assert toolchain.find_ir(tmp_path, "tool", {}, started) is None  # stale: not ours
    new = tmp_path / "deps" / "tool-2222.ll"
    new.write_text("this build's")
    assert toolchain.find_ir(tmp_path, "tool", {}, started) == new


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


def test_the_kernels_and_ip_servers_builds_have_directories_for_each_checkout(
    tmp_path, monkeypatch
):
    """The same naming as the programs': a build of a checkout never
    shares a target directory with another checkout's, or with another
    kind of build in the same one."""
    monkeypatch.setattr(kernel_rust, "ROOT", tmp_path / "one")
    monkeypatch.setattr(server_rust, "ROOT", tmp_path / "one")
    monkeypatch.setattr(fs, "ROOT", tmp_path / "one")
    one = (kernel_rust.work_dir(), server_rust.work_dir(IPD), fs.rust_work_dir())
    assert len(set(one)) == 3
    monkeypatch.setattr(kernel_rust, "ROOT", tmp_path / "two")
    monkeypatch.setattr(server_rust, "ROOT", tmp_path / "two")
    monkeypatch.setattr(fs, "ROOT", tmp_path / "two")
    two = (kernel_rust.work_dir(), server_rust.work_dir(IPD), fs.rust_work_dir())
    assert not set(one) & set(two)
    assert kernel_rust.work_dir().name.startswith("trylobite-kernel-")
    assert server_rust.work_dir(IPD).name.startswith("trylobite-ipd-")


def test_a_kernel_build_holds_its_directory_against_another(tmp_path, monkeypatch):
    monkeypatch.setattr(toolchain, "work_dir", lambda *_a, **_k: tmp_path)
    with (
        toolchain.locked(kernel_rust.work_dir()),
        (tmp_path / ".lock").open("w") as other,
        pytest.raises(BlockingIOError),
    ):
        fcntl.flock(other, fcntl.LOCK_EX | fcntl.LOCK_NB)


class StoppedBuildError(Exception):
    """Raised by a stubbed rust_ir: the build got as far as the IR."""


def build_waits_for_the_lock(work, start, monkeypatch, module):
    """A build holds work for the whole build: with the directory held,
    `start` does not reach module.rust_ir (stubbed to say so and stop);
    once it is released, it does."""
    reached = threading.Event()

    def stub(*_args, **_kwargs):
        reached.set()
        raise StoppedBuildError

    monkeypatch.setattr(module, "rust_ir", stub)

    def build():
        with contextlib.suppress(StoppedBuildError):
            start()

    with toolchain.locked(work):
        thread = threading.Thread(target=build, daemon=True)
        thread.start()
        assert not reached.wait(1), "the build did not wait for the lock"
    assert reached.wait(10), "the build did not go on once the lock was free"
    thread.join(10)


def test_a_program_build_waits_for_its_directory(tmp_path, monkeypatch):
    monkeypatch.setenv("TRYLOBITE_RUST_DIR", str(tmp_path))
    build_waits_for_the_lock(
        tmp_path,
        lambda: fs.assemble(fs.ROOT / "bin" / "whoami" / "main.rs"),
        monkeypatch,
        fs,
    )


def test_a_kernel_build_waits_for_its_directory(tmp_path, monkeypatch):
    monkeypatch.setattr(kernel_rust, "work_dir", lambda: tmp_path)
    build_waits_for_the_lock(
        tmp_path,
        lambda: kernel_rust.build(tmp_path / "out.s"),
        monkeypatch,
        kernel_rust,
    )


def test_an_ip_server_build_waits_for_its_directory(tmp_path, monkeypatch):
    monkeypatch.setattr(server_rust, "work_dir", lambda _server: tmp_path)
    build_waits_for_the_lock(
        tmp_path,
        lambda: server_rust.build("ipd", tmp_path / "out.s"),
        monkeypatch,
        server_rust,
    )


def _artifact(crate: str, file: str) -> str:
    """A line of cargo's JSON messages: a built crate and its file."""
    return json.dumps(
        {"reason": "compiler-artifact", "target": {"name": crate}, "filenames": [file]}
    )


def _ir(release, crate: str, hash: str, when: float):
    """IR as cargo leaves it since 1.100: build/<crate>/<hash>/out/."""
    ll = release / "build" / crate / hash / "out" / f"{crate}-{hash}.ll"
    ll.parent.mkdir(parents=True)
    ll.write_text(f"{crate} {hash}")
    os.utime(ll, (when, when))
    return ll


def test_the_kernel_takes_this_builds_core_not_a_newer_one(tmp_path):
    """Another rustc of the same release (Homebrew's and rustup's) hashes
    core differently and leaves its IR beside ours; when ours is up to
    date and writes none, theirs is newer. The kernel's build takes the
    IR of the hashes cargo named, not the newest (#198)."""
    started = time.time() - 1
    kernel = _ir(tmp_path, "trykern", "1111", started + 5)
    core = _ir(tmp_path, "core", "aaaa", started - 100)
    sha2 = _ir(tmp_path, "sha2", "cccc", started - 100)
    _ir(tmp_path, "core", "bbbb", started - 10)  # the other rustc's, newer
    _ir(tmp_path, "sha2", "dddd", started - 10)
    messages = "\n".join(
        [
            _artifact("core", "/t/libcore-aaaa.rlib"),
            _artifact("sha2", "/t/libsha2-cccc.rlib"),
            _artifact("trykern", "/t/libtrykern.a"),  # a staticlib: no hash
        ]
    )
    assert kernel_rust.pick_ir(tmp_path, messages, started) == [kernel, core, sha2]


def test_a_server_takes_this_builds_crates_not_newer_ones(tmp_path):
    started = time.time() - 1
    mine = {
        c: _ir(tmp_path, c, "a" * (i + 1), started - 100)
        for i, c in enumerate(IPD.crates)
    }
    for c in IPD.crates:
        _ir(tmp_path, c, "ffff", started - 10)  # the other rustc's, newer
    messages = "\n".join(
        _artifact(c, f"/t/lib{c}-{mine[c].stem.split('-')[1]}.rlib") for c in IPD.crates
    )
    assert server_rust.pick_ir(IPD, tmp_path, messages, started) == [
        mine[c] for c in IPD.crates
    ]
