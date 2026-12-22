"""The Rust toolchain the build pins, and cargo's environment for it.

rust-toolchain.toml names an exact release, so that every machine builds
the same Rust programs and kernel, and `make benchmark` counts the same
steps everywhere: another rustc means another LLVM, other code, and
another count. rustup reads the file in the repository (the kernel's
crate) and in each program's project, which gets a copy of it (fs.py),
and installs the release with rust-src and the target if it is missing.

rustc writes source paths into what it builds (where a panic would have
been), so a checkout or a rustup elsewhere would change the programs as
well: cargo_env() maps the repository to /trylobite and rust-src to
/rustc/COMMIT, as rustc's own standard library has it, so that no path
of the machine building them is left in them.
"""

from __future__ import annotations

import contextlib
import fcntl
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TOOLCHAIN_FILE = ROOT / "rust-toolchain.toml"
TARGET = "riscv32imac-unknown-none-elf"
RUSTFLAGS = [
    "--emit=llvm-ir,link",
    "-Zunstable-options",
    "-Cpanic=immediate-abort",
    # sha2's loop of rounds rather than its unrolled one (crates/trycrypto):
    # SHA-512 unrolled is 84,000 trytes, half of what a program may hold.
    '--cfg=sha2_backend_soft="compact"',
]


def work_dir(kind: str, slot: str = "", root: Path = ROOT) -> Path:
    """Where a build of `kind` ("rust" for the programs, "kernel", "ipd")
    keeps its cargo projects and target directory: one per user, per
    checkout (a digest of its path) and per slot (a test worker, a prebuild
    process). Their Cargo.toml and sources name one checkout's files, so
    two checkouts on one machine, such as agents' worktrees, must never
    share one."""
    where = hashlib.sha256(str(root).encode()).hexdigest()[:8]
    name = f"trylobite-{kind}-{os.getuid()}-{where}" + (f"-{slot}" if slot else "")
    return Path(tempfile.gettempdir()) / name


def checkout_dirs(root: Path = ROOT) -> list[Path]:
    """Every work directory this checkout has made, of any kind and slot
    (work_dir's names), and no other checkout's or user's."""
    base = f"-{os.getuid()}-{hashlib.sha256(str(root).encode()).hexdigest()[:8]}"
    found = Path(tempfile.gettempdir()).glob(f"trylobite-*{base}*")
    return sorted(
        d for d in found if re.fullmatch(rf"trylobite-\w+{base}(-\w+)?", d.name)
    )


@contextlib.contextmanager
def locked(work: Path):
    """Hold a work directory for one build, from cargo's clean to the end
    of `detrytus ll` reading its IR: a second build in it (another run of
    the same checkout) waits, rather than clean the IR away."""
    work.mkdir(parents=True, exist_ok=True)
    with (work / ".lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def pinned() -> str:
    """The release rust-toolchain.toml names, such as 1.100.1."""
    return tomllib.loads(TOOLCHAIN_FILE.read_text())["toolchain"]["channel"]


def rustc_info(cwd: Path) -> dict[str, str]:
    """`rustc -vV` as run in cwd, so with the toolchain rustup picks
    there: release, commit-hash and so on."""
    done = subprocess.run(
        ["rustc", "-vV"], cwd=cwd, capture_output=True, text=True, check=True
    )
    return dict(
        line.split(": ", 1) for line in done.stdout.splitlines() if ": " in line
    )


def check(info: dict[str, str]) -> None:
    """Warn once when the rustc in use is not the pinned one: a Rust
    without rustup ignores rust-toolchain.toml."""
    want, have = pinned(), info.get("release", "unknown")
    if have != want and not os.environ.get("_TRYLOBITE_RUSTC_WARNED"):
        os.environ["_TRYLOBITE_RUSTC_WARNED"] = "1"
        print(
            f"warning: rustc {have} is not the {want} rust-toolchain.toml pins:"
            " the Rust programs, and step counts, will differ from other machines",
            file=sys.stderr,
        )


def sysroot(cwd: Path) -> Path:
    done = subprocess.run(
        ["rustc", "--print", "sysroot"],
        cwd=cwd,
        capture_output=True,
        text=True,
        check=True,
    )
    return Path(done.stdout.strip())


def cargo_home() -> Path:
    """Where cargo keeps what it fetches: $CARGO_HOME, or ~/.cargo."""
    return Path(os.environ.get("CARGO_HOME") or Path.home() / ".cargo")


def link_root(project: Path) -> None:
    """Make `project/root` a link to the checkout, so that its Cargo.toml
    can name the checkout's crates as `root/crates/NAME`. Cargo hashes a
    path dependency inside the project relative to it, and one outside by
    its absolute path, and that hash is in every symbol the crate defines:
    named by absolute path, one commit builds differently in each worktree
    (#248)."""
    link = project / "root"
    link.unlink(missing_ok=True)
    link.symlink_to(ROOT)


def cargo_env(cwd: Path, target_dir: Path) -> tuple[dict[str, str], Path]:
    """The environment to run cargo in, in cwd, for detrytus' Rust
    target: build-std allowed, IR written, panics as traps, and the
    machine's paths mapped away (CARGO_ENCODED_RUSTFLAGS keeps a path
    with spaces in it whole); and the target directory it builds in,
    one under target_dir for each release, so that IR another rustc left
    there is never taken for this one's."""
    info = rustc_info(cwd)
    check(info)
    commit = info.get("commit-hash", "unknown")
    if not re.fullmatch(r"[0-9a-f]+", commit):
        commit = info.get("release", "unknown")
    src = sysroot(cwd) / "lib" / "rustlib" / "src" / "rust"
    flags = [
        *RUSTFLAGS,
        f"--remap-path-prefix={src}=/rustc/{commit}",
        f"--remap-path-prefix={ROOT}=/trylobite",
        # The checkout as a project names it (link_root), relative to the project.
        "--remap-path-prefix=root=/trylobite",
        # The crates.io sources (crates/trycrypto's), wherever cargo keeps them.
        f"--remap-path-prefix={cargo_home()}=/cargo",
    ]
    target = target_dir / f"{info.get('release', 'unknown')}-{commit[:9]}"
    env = {
        **os.environ,
        "RUSTC_BOOTSTRAP": "1",
        "CARGO_ENCODED_RUSTFLAGS": "\x1f".join(flags),
        "CARGO_TARGET_DIR": str(target),
    }
    env.pop("RUSTFLAGS", None)
    return env, target


def crate_hashes(messages: str) -> dict[str, str]:
    """Each crate of a build by the hash cargo gave it, from the
    artifacts its JSON messages name (libtrystd-HASH.rlib): the IR
    beside another build's crate of the same name, built with other
    settings, names other symbols."""
    hashes: dict[str, str] = {}
    for line in messages.splitlines():
        message = json.loads(line) if line.startswith("{") else {}
        if message.get("reason") != "compiler-artifact":
            continue
        for artifact in message.get("filenames", []):
            m = re.fullmatch(r"lib(\w+)-([0-9a-f]+)\.(rlib|a)", Path(artifact).name)
            if m:
                hashes[m.group(1)] = m.group(2)
    return hashes


def find_ir(
    release: Path, crate: str, hashes: dict[str, str], since: float = 0.0
) -> Path | None:
    """The IR of a crate of this build. For a crate cargo named by its
    hash, only the IR of that hash, never another build's of the same name
    (other settings, other symbols). The program's own library has no hash
    in cargo's messages (a staticlib's file has none), so for a crate not
    named, the newest IR of that name written since `since`, the start of
    this build."""
    if crate in hashes:
        found = sorted(release.rglob(f"{crate}-{hashes[crate]}.ll"))
        return found[0] if found else None
    fresh = [p for p in release.rglob(f"{crate}-*.ll") if p.stat().st_mtime >= since]
    return max(fresh, key=lambda p: p.stat().st_mtime, default=None)
