#!/usr/bin/env python3
"""Build the Rust part of a server of the kernel image (docs/kernel.md).

    tools/server.py [--server {fsd,ipd}] [-o FILE]
                    servers/fsd/fsd-rust.s from servers/fsd (the default), or
                    servers/ipd/ipd-rust.s from servers/ipd

cargo builds the crate, the crates it uses and core for detrytus's Rust
target, and `detrytus ll` translates their LLVM IR into assembly, only
the server's entry (fsd_main, ipd_main) and what it calls. The server's
assembly (servers/fsd/fsd.s, servers/ipd/ipd.s) includes the result in its
program's section, after its start code and runtime. The build fails if
the deepest chain of calls could take more stack than the server maps at
boot (stack_budget).

A program of the image shares the build's one symbol table with the
kernel and every other program (AGENTS.md), and the kernel's Rust has
core's functions and runtime helpers of the same names: so every name
the translation defines, and the runtime functions it calls (memcpy and
the rest, which the server's assembly provides), get the server's prefix
(`fs$`, `ip$`).
"""

from __future__ import annotations

import argparse
import os
import re
import shutil
import sys
import tempfile
import time
from dataclasses import dataclass
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from tools import fs, toolchain
from tools.kernel import RUST_TARGET, BuildError, run

ROOT = Path(__file__).resolve().parent.parent
# What LLVM calls without the program asking: the server's assembly has
# them, prefixed.
RUNTIME = {"abort", "memcpy", "memmove", "memset", "memcmp", "bcmp"}
# The system-call entry every server's Rust makes its calls through
# (crates/trysys), and its abort: put ahead of the translation, so that
# each server has its own copy, prefixed.
SHARED = ROOT / "lib" / "rust-sys.s"


@dataclass(frozen=True)
class Server:
    crate: Path  # its Rust crate
    out: Path  # the translation, which the server's assembly includes
    entry: str  # what the assembly calls, and the root of the translation
    prefix: str  # on every name the translation defines
    crates: tuple[str, ...]  # whose IR is translated: the crate, what it uses, core
    asm: tuple[Path, ...]  # the assembly the translation calls (leaves, runtime)
    # Functions that call themselves, and how deep they may go.
    recursive: dict[str, int]
    # The stack pages below its own that the server maps at boot
    # (include/layout.s).
    stack_pages_symbol: str

    @property
    def name(self) -> str:
        return self.crate.name


# Each server keeps its crate, its assembly and the translation in its
# directory of servers/.
SERVERS_DIR = ROOT / "servers"

SERVERS = {
    # tryfs's mount walks the tree, which is at most DEPTH (tree.rs) levels.
    # servers/fsd/fsd.s includes fs_sum.s, fs_find.s and fs_copy.s.
    "fsd": Server(
        crate=SERVERS_DIR / "fsd",
        out=SERVERS_DIR / "fsd" / "fsd-rust.s",
        entry="fsd_main",
        prefix="fs$",
        crates=("fsd", "tryfs", "trysys", "trynum", "core"),
        asm=tuple(
            SERVERS_DIR / "fsd" / f
            for f in ("fsd.s", "fs_sum.s", "fs_find.s", "fs_copy.s")
        ),
        recursive={"4walk": 8},
        stack_pages_symbol="FS_STACK_PAGES",
    ),
    # servers/ipd/ipd.s includes ip_sum.s, ip_copy.s, ip_order.s and ip_rt.s.
    "ipd": Server(
        crate=SERVERS_DIR / "ipd",
        out=SERVERS_DIR / "ipd" / "ipd-rust.s",
        entry="ipd_main",
        prefix="ip$",
        crates=("ipd", "trysys", "trynum", "core"),
        asm=tuple(
            SERVERS_DIR / "ipd" / f
            for f in ("ipd.s", "ip_sum.s", "ip_copy.s", "ip_order.s", "ip_rt.s")
        ),
        recursive={},
        stack_pages_symbol="IP_STACK_PAGES",
    ),
}

LABEL = re.compile(r"^([A-Za-z_$.][\w$.]*):", re.M)
NAME = re.compile(r"[A-Za-z_$.][\w$.]*")


def asm_leaf(texts: list[str]) -> int:
    """The largest frame any function of the assembly takes, read as
    functions() reads the translation's: the frame walk sees only the
    translation, and these functions are its leaves (they call nothing
    back; the server's main, which calls the entry, takes no frame)."""
    return max((n for t in texts for n in functions(t)[0].values()), default=0)


def work_dir(server: Server) -> Path:
    """This checkout's directory for the server's crates' cargo target."""
    return toolchain.work_dir(server.name, root=ROOT)


def project(server: Server) -> Path:
    """The server's crate as cargo builds it: in the work directory, with
    its manifest naming the crates beside it through `root`
    (toolchain.link_root), so that the build does not depend on where the
    checkout is (#248). Its sources and lock are the crate's own, linked."""
    where = work_dir(server) / "project"
    where.mkdir(parents=True, exist_ok=True)
    manifest = (server.crate / "Cargo.toml").read_text()
    (where / "Cargo.toml").write_text(manifest.replace("../../crates/", "root/crates/"))
    toolchain.link_root(where)
    # Linked too: the sources; the pinned toolchain, which rustup reads
    # here; and, with it, what crates/trystd/build.rs finds in the first
    # directory above the manifest that has the toolchain file.
    for name, to in (
        ("src", server.crate / "src"),
        ("rust-toolchain.toml", toolchain.TOOLCHAIN_FILE),
        ("include", ROOT / "include"),
        ("Cargo.lock", server.crate / "Cargo.lock"),  # cargo writes through it
    ):
        (where / name).unlink(missing_ok=True)
        (where / name).symlink_to(to)
    return where


def rust_ir(server: Server) -> list[Path]:
    """The LLVM IR of the server's crates and of core."""
    cargo = shutil.which("cargo")
    if cargo is None:
        raise BuildError(f"no cargo to build {server.name}'s Rust with")
    where = project(server)
    env, target = toolchain.cargo_env(where, work_dir(server))
    args = ["--release", "--target", RUST_TARGET]
    # Every crate but core cleaned first, so their IR is written afresh: a
    # build cargo thinks is up to date writes none.
    for crate in server.crates[:-1]:
        run(
            [cargo, "clean", "--quiet", "-p", crate, *args],
            cwd=where,
            env=env,
        )
    started = time.time() - 1  # file times may be coarse
    messages = run(
        [cargo, "build", "--quiet", "-Zbuild-std=core", "--message-format=json", *args],
        cwd=where,
        env=env,
    )
    # Where cargo leaves the IR moved in 1.100, so look under the whole
    # release directory.
    release = target / RUST_TARGET / "release"
    return pick_ir(server, release, messages, started)


def pick_ir(server: Server, release: Path, messages: str, started: float) -> list[Path]:
    """The IR of the server's crates, in server.crates' order, from what
    cargo left in release: each of the hash cargo's messages name for this
    build, as the kernel's (kernel.pick_ir, #198); the server's own crate,
    a staticlib with no hash there, the one written since `started`."""
    hashes = toolchain.crate_hashes(messages)
    found = []
    for crate in server.crates:
        ir = toolchain.find_ir(release, crate, hashes, started)
        if ir is None:
            raise BuildError(f"cargo left no LLVM IR for {crate} in {release}")
        found.append(ir)
    return found


def prefixed(text: str, server: Server) -> str:
    """The translation with every name it defines, and the runtime's,
    prefixed."""
    names = set(LABEL.findall(text)) | RUNTIME
    return NAME.sub(lambda m: server.prefix + m[0] if m[0] in names else m[0], text)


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


def stack_depth(text: str, server: Server) -> tuple[int, list[str]]:
    """The most stack the translation can take from entry down: each
    function's frame (its first addi sp, sp, -N, and the largest after it,
    which makes room for a call's arguments), along its deepest chain of
    calls, a jump to another function counted as a call, and a call through
    a pointer as a call to every function whose address the translation
    writes as data. A function that
    calls itself counts the server's recursive bound times; any other
    recursion is a BuildError."""
    frames, calls = functions(text)
    memo: dict[str, tuple[int, list[str]]] = {}

    def deepest(f: str, chain: tuple[str, ...]) -> tuple[int, list[str]]:
        if f in chain:
            raise BuildError(f"{server.name} recurses: {' -> '.join((*chain, f))}")
        if f not in memo:
            others = calls.get(f, set()) - {f}
            below = max(
                (deepest(g, (*chain, f)) for g in others),
                default=(0, []),
            )
            times = 1
            if f in calls.get(f, ()):
                bound = [n for name, n in server.recursive.items() if name in f]
                if not bound:
                    raise BuildError(f"{server.name} recurses without a bound: {f}")
                times = bound[0]
            memo[f] = times * frames.get(f, 0) + below[0], [f, *below[1]]
        return memo[f]

    return deepest(server.entry, ())


# The stack runs down from V_USER, where the server's main (fs_main)
# points sp, through the lower half of the image's first page and the
# server's stack pages below it (stack_pages_symbol), which its main
# maps at boot: 9,840 trytes of whole words in the half (a word is
# centred: the one at sp covers sp - 1 to sp + 1, so the lowest is at
# V_USER - 9840, where fs_main's store goes for page 0) and PAGE for
# each page. The deepest chain of calls must fit in those, so that no
# page is taken while the server serves a call: past them the stack
# would still grow, but a page the kernel has not got then ends the
# server mid-call. Less the largest frame of the assembly the
# translation calls (fs_find's word today), which the frame walk over
# the translation cannot see. System calls take none of the user stack
# (kernel/trap.s switches to the process record), and the server
# catches no signals, so nothing else goes below it.
def stack_budget(server: Server) -> int:
    """The trytes of stack the server has for the translation's frames."""
    leaf = asm_leaf([p.read_text() for p in server.asm])
    return 9840 + fs.L[server.stack_pages_symbol] * fs.PAGE - leaf


def check_stack(text: str, server: Server) -> int:
    """The translation's deepest chain of calls, in trytes; a BuildError
    naming it if it could take more stack than the server has."""
    depth, chain = stack_depth(text, server)
    budget = stack_budget(server)
    if depth > budget:
        raise BuildError(
            f"{server.name} may take {depth} trytes of stack, more than "
            f"{budget}: {' -> '.join(chain)}"
        )
    return depth


def build(name: str, out: Path) -> Path:
    server = SERVERS[name]
    binary = os.environ.get("DETRYTUS") or shutil.which("detrytus")
    if binary is None:
        raise BuildError(
            "no detrytus command: run tools/install-detrytus, or set DETRYTUS"
        )
    with toolchain.locked(work_dir(server)), tempfile.TemporaryDirectory() as work:
        ir = rust_ir(server)
        raw = Path(work) / f"{name}.s"
        command = [binary, "ll", "--no-binary-float", "--root", server.entry]
        run([*command, *map(str, ir), "-o", str(raw)])
        text = raw.read_text()
        check_stack(text, server)
        text = SHARED.read_text() + text
        out.write_text(prefixed(text, server))
    return out


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "--server", choices=SERVERS, default="fsd", help="which one (default fsd)"
    )
    parser.add_argument(
        "-o", type=Path, help="where (default: the server's out, in its directory)"
    )
    args = parser.parse_args(argv)
    try:
        build(args.server, args.o or SERVERS[args.server].out)
    except BuildError as e:
        print(f"tools/server.py: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
