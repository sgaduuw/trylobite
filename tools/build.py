"""What the tools that build the kernel image share (tools/kernel.py,
tools/server.py): running a command, and building a Tryst section."""

from __future__ import annotations

import os
import re
import shutil
import subprocess
import sys
import tempfile
from collections.abc import Mapping
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


class BuildError(Exception):
    pass


def run(command: list[str], **kwargs) -> str:
    """Run command; what it wrote to stdout."""
    done = subprocess.run(command, capture_output=True, text=True, **kwargs)
    if done.returncode != 0:
        raise BuildError(done.stderr.strip() or done.stdout.strip())
    return done.stdout


def detrytus() -> str:
    """The detrytus command: $DETRYTUS, or the one on the PATH."""
    binary = os.environ.get("DETRYTUS") or shutil.which("detrytus")
    if binary is None:
        raise BuildError(
            "no detrytus command: run tools/install-detrytus, or set DETRYTUS"
        )
    return binary


def named_crates(
    section: Path, crates: Mapping[str, Path], root: Path
) -> dict[str, Path]:
    """The crates a section's sources name (`use tryfs::...`, `tryfs::fs::
    Fs`). Only the crates in use are told to the compiler, so that a source
    root that uses none (the tests' scratch ones, which have no tryst/tryfs)
    builds, and so that tryfs's generated layout.tst is written only for a
    source that needs it (ensure_layout). A crate in use may name another
    in its root file, which crates lists after it."""
    sources = [p.read_text() for p in (root / section).parent.rglob("*.tst")]
    named = {}
    for name, path in crates.items():
        if any(re.search(rf"\b{name}::", text) for text in sources):
            named[name] = path
            if (root / path).exists():  # layout.tst may not be written yet
                sources.append((root / path).read_text())
    return named


# What tryst/tryfs/layout.tst is written from: the Makefile's rule for it
# has the same three prerequisites.
LAYOUT_TOOL = ROOT / "tools" / "layout-tst"
LAYOUT_FROM = (ROOT / "include" / "layout.s", LAYOUT_TOOL, ROOT / "tools" / "fs.py")


def ensure_layout(root: Path) -> None:
    """Write tryst/tryfs/layout.tst under root if it is missing or older than
    what it is written from. It is generated and git ignores it, so a clean
    checkout has none, and the compiler refuses a tryfs without it: the
    Makefile writes it first, but a build that is not run by make (pytest's,
    the tool's own) would fail on it."""
    layout = root / "tryst" / "tryfs" / "layout.tst"
    if layout.exists() and all(
        layout.stat().st_mtime >= source.stat().st_mtime for source in LAYOUT_FROM
    ):
        return
    layout.parent.mkdir(parents=True, exist_ok=True)  # a root with no tryfs
    run([sys.executable, str(LAYOUT_TOOL), str(layout)])


# The first line of a section built with its debug asserts. The compiler's
# output does not say, and the Makefile reads this to build the section
# again when FSD_CHECKS asks for the other kind.
CHECKS_LINE = "# Built with --checks: the debug asserts are in."


def section(
    file: Path,
    prefix: str,
    crates: Mapping[str, Path],
    root: Path = ROOT,
    checks: bool = False,
) -> str:
    """The section `detrytus tryst` builds from file, its names under prefix
    (`fs$`), with those of crates it names, and its debug asserts if checks.
    The compiler runs in root, which the paths are relative to, so that the
    ones it writes into its comments are the same wherever the checkout is.

    Its panics go to prefix's own tryst_panic. The compiler calls it by its
    bare name, which the image's one symbol table could give to one section
    only: every other's panic would jump to that one's address, in a process
    that has other code there."""
    named = named_crates(file, crates, root)
    if "tryfs" in named or "layout" in named:
        ensure_layout(root)
    command = [detrytus(), "tryst", str(file)]
    for crate, path in named.items():
        command += ["--crate", f"{crate}={path}"]
    with tempfile.TemporaryDirectory() as work:
        raw = Path(work) / "section.s"
        command += ["--section", prefix.rstrip("$"), "-S", "-o", str(raw)]
        command += ["--checks"] if checks else []
        run(command, cwd=root)
        text = raw.read_text()
    text = re.sub(r"(?<![\w$.])tryst_panic(?![\w$.])", f"{prefix}tryst_panic", text)
    return f"{CHECKS_LINE}\n{text}" if checks else text
