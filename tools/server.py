#!/usr/bin/env python3
"""Build the Rust part of a server of the kernel image (docs/kernel.md).

    tools/server.py [-o FILE]    user/fsd-rust.s, from user/rust/fsd

cargo builds the crate, the crates it uses and core for detrytus's Rust
target, and `detrytus ll` translates their LLVM IR into assembly, only
the server's entry (fsd_main) and what it calls. user/fsd.s includes
the result in its program's section, after its start code and runtime.
The build fails if the deepest chain of calls could take more stack
than the server maps at boot (STACK).

A program of the image shares the build's one symbol table with the
kernel and every other program (AGENTS.md), and the kernel's Rust has
core's functions and runtime helpers of the same names: so every name
the translation defines, and the runtime functions it calls (memcpy and
the rest, which user/fsd.s provides), get the server's prefix, `fs$`.
"""

from __future__ import annotations

import argparse
import os
import re
import shutil
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from tools import fs, toolchain
from tools.kernel import RUST_TARGET, BuildError, run

ROOT = Path(__file__).resolve().parent.parent
CRATE = ROOT / "user" / "rust" / "fsd"
OUT = ROOT / "user" / "fsd-rust.s"
ENTRY = "fsd_main"
PREFIX = "fs$"
# What LLVM calls without the program asking: user/fsd.s has them, prefixed.
RUNTIME = {"abort", "memcpy", "memmove", "memset", "memcmp", "bcmp"}
CRATES = ("fsd", "tryfs", "core")

# The assembly user/fsd.s has, which the translation calls (fs_sum.s and
# fs_copy.s are included there).
ASM = tuple(ROOT / "user" / f for f in ("fsd.s", "fs_sum.s", "fs_copy.s"))

# Functions that call themselves, and how deep they may go: tryfs's
# mount walks the tree, which is at most DEPTH (tree.rs) levels.
RECURSIVE = {"4walk": 8}

LABEL = re.compile(r"^([A-Za-z_$.][\w$.]*):", re.M)
NAME = re.compile(r"[A-Za-z_$.][\w$.]*")


def asm_leaf(texts: list[str]) -> int:
    """The largest frame any function of the assembly takes, read as
    functions() reads the translation's: the frame walk sees only the
    translation, and these functions are its leaves (they call nothing
    back; fs_main, which calls the entry, takes no frame)."""
    return max((n for t in texts for n in functions(t)[0].values()), default=0)


def work_dir() -> Path:
    """This checkout's directory for the crates' cargo target."""
    return toolchain.work_dir("fsd", root=ROOT)


def rust_ir() -> list[Path]:
    """The LLVM IR of the crate, of tryfs and of core."""
    cargo = shutil.which("cargo")
    if cargo is None:
        raise BuildError("no cargo to build the file server's Rust with")
    env, target = toolchain.cargo_env(CRATE, work_dir())
    args = ["--release", "--target", RUST_TARGET]
    # Cleaned first, so their IR is written afresh: a build cargo thinks
    # is up to date writes none.
    for crate in CRATES[:2]:
        run([cargo, "clean", "--quiet", "-p", crate, *args], cwd=CRATE, env=env)
    run([cargo, "build", "--quiet", "-Zbuild-std=core", *args], cwd=CRATE, env=env)
    # Where cargo leaves the IR moved in 1.100, so look under the whole
    # release directory.
    release = target / RUST_TARGET / "release"
    found = []
    for crate in CRATES:
        ir = sorted(release.rglob(f"{crate}-*.ll"), key=lambda p: p.stat().st_mtime)
        if not ir:
            raise BuildError(f"cargo left no LLVM IR for {crate} in {release}")
        found.append(ir[-1])
    return found


def prefixed(text: str) -> str:
    """The translation with every name it defines, and the runtime's,
    prefixed."""
    names = set(LABEL.findall(text)) | RUNTIME
    return NAME.sub(lambda m: PREFIX + m[0] if m[0] in names else m[0], text)


def functions(text: str) -> tuple[dict[str, int], dict[str, set[str]]]:
    """Each function's frame in trytes, and the functions it calls."""
    frames: dict[str, int] = {}
    first: dict[str, int] = {}
    pushed: dict[str, int] = {}
    calls: dict[str, set[str]] = {}
    pointers: set[str] = set()
    local = re.compile(r"\$[LS]\d+$")
    current = None
    for line in text.splitlines():
        m = LABEL.match(line)
        if m and not local.search(m[1]):
            current = m[1]
            frames[current], calls[current] = 0, set()
            continue
        if current is None:
            continue
        m = re.search(r"addi\s+sp, sp, -(\d+)", line)
        if m:  # the frame, then room for a call's arguments on the stack
            n = int(m[1])
            if current not in first:
                first[current] = n
            else:
                pushed[current] = max(pushed.get(current, 0), n)
            frames[current] = first[current] + pushed.get(current, 0)
        m = re.search(r"\b(?:call|tail|j)\s+([\w$.]+)", line)
        if m and not local.search(m[1]):  # a call, or a jump to a function
            calls[current].add(m[1])
        if re.search(r"\bjalr\s+ra,", line):  # a call through a pointer
            pointers.add(current)
    # A call through a pointer may reach any function whose address the
    # translation writes as data (a dyn's vtable, every entry of a line):
    # count each as its callee. Not seen: a function's address taken with
    # `la`, or a tail call through a register (`jalr zero, 0(reg)`); the
    # translation has neither today (checked 2026-12-03).
    taken = {
        name
        for line in re.findall(r"^\s*\.tryte\b.*$", text, re.M)
        for name in re.findall(r"\(([\w$.]+)\)", line)
    } & set(frames)
    for f in pointers:
        calls[f] |= taken
    return frames, calls


def stack_depth(text: str, entry: str = ENTRY) -> tuple[int, list[str]]:
    """The most stack the translation can take from entry down: each
    function's frame (its first addi sp, sp, -N, and the largest after it,
    which makes room for a call's arguments), along its deepest chain of
    calls, a jump to another function counted as a call, and a call through
    a pointer as a call to every function whose address the translation
    writes as data. A function that
    calls itself counts RECURSIVE's bound times; any other recursion is a
    BuildError."""
    frames, calls = functions(text)
    memo: dict[str, tuple[int, list[str]]] = {}

    def deepest(f: str, chain: tuple[str, ...]) -> tuple[int, list[str]]:
        if f in chain:
            raise BuildError(f"the file server recurses: {' -> '.join((*chain, f))}")
        if f not in memo:
            others = calls.get(f, set()) - {f}
            below = max(
                (deepest(g, (*chain, f)) for g in others),
                default=(0, []),
            )
            times = 1
            if f in calls.get(f, ()):
                bound = [n for name, n in RECURSIVE.items() if name in f]
                if not bound:
                    raise BuildError(f"the file server recurses without a bound: {f}")
                times = bound[0]
            memo[f] = times * frames.get(f, 0) + below[0], [f, *below[1]]
        return memo[f]

    return deepest(entry, ())


# The stack runs down from V_USER, where fs_main points sp, through the
# lower half of the image's first page and the FS_STACK_PAGES pages below
# it, which fs_main maps at boot: 9,840 trytes of whole words in the
# half (a word is centred: the one at sp covers sp - 1 to sp + 1, so
# the lowest is at
# V_USER - 9840, where fs_main's store goes for page 0) and PAGE for
# each page. The deepest chain of calls must fit in those, so that no
# page is taken while the server serves a call: past them the stack
# would still grow, but a page the kernel has not got then ends the
# server mid-call. Less ASM_LEAF, the largest frame of the assembly the
# translation calls (fs_find's word today), which the frame walk over
# the translation cannot see. System calls take none of the user stack
# (kernel/trap.s switches to the process record), and the server
# catches no signals, so nothing else goes below it.
ASM_LEAF = asm_leaf([p.read_text() for p in ASM])
STACK = 9840 + fs.L["FS_STACK_PAGES"] * fs.PAGE - ASM_LEAF


def check_stack(text: str) -> int:
    """The translation's deepest chain of calls, in trytes; a BuildError
    naming it if it could take more stack than STACK."""
    depth, chain = stack_depth(text)
    if depth > STACK:
        raise BuildError(
            f"the file server may take {depth} trytes of stack, more than "
            f"{STACK}: {' -> '.join(chain)}"
        )
    return depth


def build(out: Path = OUT) -> Path:
    binary = os.environ.get("DETRYTUS") or shutil.which("detrytus")
    if binary is None:
        raise BuildError(
            "no detrytus command: run tools/install-detrytus, or set DETRYTUS"
        )
    with toolchain.locked(work_dir()), tempfile.TemporaryDirectory() as work:
        ir = rust_ir()
        raw = Path(work) / "fsd.s"
        run([binary, "ll", "--root", ENTRY, *map(str, ir), "-o", str(raw)])
        text = raw.read_text()
        check_stack(text)
        out.write_text(prefixed(text))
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
        print(f"tools/server.py: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
