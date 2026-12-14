#!/usr/bin/env python3
"""Build the Rust part of the kernel (docs/kernel.md, "Rust in the kernel").

    tools/kernel.py [-o FILE]    kernel/trykern.s, from kernel/rust/trykern

cargo builds the crate and core for detrytus's Rust target, and `detrytus
ll` (with $DETRYTUS, or detrytus on the PATH) translates their LLVM IR
into assembly that include/kernel.s includes: its code in the kernel's
section, its data in the kernel's data section, its pointers signed so
that it reaches the kernel's addresses below 0, and only the functions
named rk_* and what they call (detrytus docs/rust.md). Building needs a
Rust toolchain with rust-src and the riscv32imac-unknown-none-elf target.
"""

from __future__ import annotations

import argparse
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

try:
    from tools import toolchain
except ImportError:  # run as a script: tools/ is on the path, not the repository
    import toolchain  # type: ignore[no-redef]

ROOT = Path(__file__).resolve().parent.parent
CRATE = ROOT / "kernel" / "rust" / "trykern"
OUT = ROOT / "kernel" / "trykern.s"
RUST_TARGET = "riscv32imac-unknown-none-elf"
SECTIONS = "kernel,kdata"  # include/kernel.s and kernel/data.s place them
# What build-std builds beside core, which the kernel does not take.
TOOLCHAIN_CRATES = ("compiler_builtins", "rustc_std_workspace_core")


class BuildError(Exception):
    pass


def run(command: list[str], **kwargs) -> str:
    """Run command; what it wrote to stdout."""
    done = subprocess.run(command, capture_output=True, text=True, **kwargs)
    if done.returncode != 0:
        raise BuildError(done.stderr.strip() or done.stdout.strip())
    return done.stdout


def work_dir() -> Path:
    """This checkout's directory for the crate's cargo target."""
    return toolchain.work_dir("kernel", root=ROOT)


def rust_ir() -> list[Path]:
    """The LLVM IR of the crate and of core, the crate's first."""
    cargo = shutil.which("cargo")
    if cargo is None:
        raise BuildError("no cargo to build the kernel's Rust with")
    env, target = toolchain.cargo_env(CRATE, work_dir())
    args = ["--release", "--target", RUST_TARGET]
    # Cleaned first, so its IR is written afresh: a build cargo thinks is
    # up to date writes none.
    run([cargo, "clean", "--quiet", "-p", "trykern", *args], cwd=CRATE, env=env)
    started = time.time() - 1  # file times may be coarse
    messages = run(
        [cargo, "build", "--quiet", "-Zbuild-std=core", "--message-format=json", *args],
        cwd=CRATE,
        env=env,
    )
    release = target / RUST_TARGET / "release"
    return pick_ir(release, messages, started)


def pick_ir(release: Path, messages: str, started: float) -> list[Path]:
    """The IR to translate, from what cargo left in release: trykern's,
    core's, then the crates trykern depends on (Cargo.lock: chacha20 and
    sha2, and theirs). Each crate's of the hash cargo's messages name for
    this build, never the newest of its name: another rustc of the same
    release (Homebrew's and rustup's) hashes core differently, and when
    ours is up to date it writes no IR, so theirs can be newer (#198).
    trykern, a staticlib, has no hash in the messages: its IR is the one
    written since `started` (it was cleaned first)."""
    hashes = toolchain.crate_hashes(messages)
    crate = toolchain.find_ir(release, "trykern", hashes, started)
    core = toolchain.find_ir(release, "core", hashes, started)
    if crate is None or core is None:
        raise BuildError(f"cargo left no LLVM IR for trykern in {release}")
    skip = {"trykern", "core", *TOOLCHAIN_CRATES}
    found = (toolchain.find_ir(release, c, hashes) for c in set(hashes) - skip)
    return [crate, core, *sorted(filter(None, found))]


def roots(ir: Path) -> list[str]:
    """The functions the assembly calls: every rk_* the crate defines."""
    return sorted(set(re.findall(r"^define [^@]*@(rk_\w+)\(", ir.read_text(), re.M)))


def build(out: Path = OUT) -> Path:
    binary = os.environ.get("DETRYTUS") or shutil.which("detrytus")
    if binary is None:
        raise BuildError(
            "no detrytus command: run tools/install-detrytus, or set DETRYTUS"
        )
    with toolchain.locked(work_dir()):
        ir = rust_ir()
        names = roots(ir[0])
        if not names:
            raise BuildError("trykern defines no rk_* function")
        command = [binary, "ll", "--signed-pointers", "--no-binary-float"]
        command += ["--sections", SECTIONS]
        for name in names:
            command += ["--root", name]
        run([*command, *map(str, ir), "-o", str(out)])
    return out


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "-o", type=Path, default=OUT, help=f"where (default {OUT.relative_to(ROOT)})"
    )
    args = parser.parse_args()
    try:
        build(args.o)
    except BuildError as e:
        print(f"tools/kernel.py: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
