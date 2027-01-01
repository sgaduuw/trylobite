"""A build comes out the same wherever the checkout is (#248).

Cargo hashes a path dependency outside the project's directory by its
absolute path, and that hash goes into every symbol the crate defines. So
the same commit built in two worktrees gave two images, and the program
cache, keyed by contents alone, served one to the other. The builds name
those crates through a link in the project (tools/toolchain.py link_root).
The servers are Tryst, which the compiler builds from paths relative to
the source root, and are held to the same.
"""

import os
import shutil
import subprocess
import sys

import pytest

from tools import fs

# What a build reads, so that a copy of the checkout is small.
NEEDED = (
    "crates",
    "include",
    "lib",
    "tools",
    "servers",
    "kernel",
    "tryst",
    "tests",
)
NEEDED_FILES = ("rust-toolchain.toml", "detrytus.rev")

# Run in a copy of the checkout, printing a digest of what it builds. The
# IR of the Rust that programs link (the mangled names are what move), a
# server's or the kernel's translation without its comments, which name the build
# directory.
SCRIPT = """
import hashlib, sys
from pathlib import Path
from tools import fs, kernel, server

what = sys.argv[1]
digest = hashlib.sha256()
if what == "program":
    for ll in fs.rust_ir(Path("lib/tryst-crypto.rs").resolve()):
        digest.update(ll.read_bytes())
else:
    out = Path("out.s")
    if what == "kernel":
        kernel.build(out)
    else:
        server.build(what, out)
    for line in out.read_text().splitlines():
        if not line.startswith("#"):
            digest.update(line.encode())
print(digest.hexdigest())
"""


@pytest.fixture
def harts() -> int:
    """Overrides tests/conftest.py's: a build has nothing to do with the
    machine's harts, so a second run would only repeat the first."""
    return 1


def checkout_copy(where, name):
    root = where / name
    for path in NEEDED:
        shutil.copytree(
            fs.ROOT / path,
            root / path,
            ignore=shutil.ignore_patterns("target", "__pycache__", "*-rust.s"),
        )
    for path in NEEDED_FILES:
        shutil.copy(fs.ROOT / path, root / path)
    return root


def start(root, what):
    """A build of `what` in a copy, with a work directory and a program
    cache of its own."""
    env = {**os.environ, "TMPDIR": str(root.parent / f"tmp-{root.name}")}
    env["TRYLOBITE_CACHE"] = str(root.parent / f"cache-{root.name}")
    env.pop("TRYLOBITE_RUST_DIR", None)  # the test worker's: one for both copies
    os.makedirs(env["TMPDIR"])
    return subprocess.Popen(
        [sys.executable, "-c", SCRIPT, what],
        cwd=root,
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )


@pytest.mark.parametrize("what", ["program", "fsd", "ipd", "kernel"])
def test_a_build_is_the_same_in_two_checkouts_at_different_paths(tmp_path, what):
    roots = [checkout_copy(tmp_path, "a"), checkout_copy(tmp_path, "longer-name")]
    builds = [start(root, what) for root in roots]  # at once: each is slow
    digests = []
    for build in builds:
        out, err = build.communicate()
        assert build.returncode == 0, err
        digests.append(out.strip())
    assert digests[0] == digests[1]
