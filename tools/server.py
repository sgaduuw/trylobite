#!/usr/bin/env python3
"""Build the Rust part of a server of the kernel image (docs/kernel.md).

    tools/server.py [--server {fsd,ipd}] [-o FILE]
                    servers/fsd/fsd-rust.s from servers/fsd (the default), or
                    servers/ipd/ipd-rust.s from servers/ipd
    tools/server.py --tryst [--tryst-root DIR] [-o FILE]
                    servers/fsd/fsd-tryst.s from tryst/fsd, the file server
                    in Tryst (detrytus docs/tryst.md, a server section)
    tools/server.py --include {rust,tryst} [-o FILE]
                    servers/fsd/fsd-impl.s, which servers/fsd/fsd.s includes:
                    the one translation it takes (FSD_IMPL, the Makefile's)

cargo builds the crate, the crates it uses and core for detrytus's Rust
target, and `detrytus ll` translates their LLVM IR into assembly, only
the server's entry (fsd_main, ipd_main) and what it calls. The server's
assembly (servers/fsd/fsd.s, servers/ipd/ipd.s) includes the result in its
program's section, after its start code and runtime. The build fails if
the deepest chain of calls could take more stack than the server maps at
boot (stack_budget).

The file server has two sources: servers/fsd in Rust and tryst/fsd in Tryst,
which `detrytus tryst` builds as a section of the same prefix (detrytus
docs/tryst.md, section 28), and the same budget checks it. FSD_IMPL (tryst,
the default, or rust) says which of the two servers/fsd/fsd.s includes,
through the generated servers/fsd/fsd-impl.s.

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
from dataclasses import dataclass, replace
from itertools import pairwise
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
class Tryst:
    """A server's Tryst source, built by `detrytus tryst` as a section."""

    # Paths relative to the source root (the repository's, unless the tool is
    # given another), so that the comments the compiler writes name them, and
    # the output is the same wherever the checkout is.
    root: Path  # the section's root file
    out: Path  # the section, which the server's assembly includes
    # The crates the compiler is told of (--crate NAME=PATH), each only when
    # the source names it (named_crates).
    crates: dict[str, Path]
    # The assembly the section calls that the Rust server does not: the host's
    # tryst_panic and system call, and the copy and fill.
    asm: tuple[Path, ...]
    # What the server's assembly includes (FSD_IMPL): the Rust translation
    # alone, or this section with its assembly.
    include: Path
    # Functions that call themselves, and how deep they may go.
    recursive: dict[str, int]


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
    tryst: Tryst | None = None
    # Whether a function begins after a `# fn` header, as in Tryst's
    # output, where a function's own labels look like any other symbol,
    # not at every label that is not a local one, as in the translation's.
    by_header: bool = False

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
        tryst=Tryst(
            root=Path("tryst/fsd/lib.tst"),
            out=SERVERS_DIR / "fsd" / "fsd-tryst.s",
            crates={"tryfs": Path("tryst/tryfs/lib.tst")},
            asm=(
                SERVERS_DIR / "fsd" / "fs_tryst.s",
                SERVERS_DIR / "fsd" / "fs_tcopy.s",
            ),
            include=SERVERS_DIR / "fsd" / "fsd-impl.s",
            # The mount's walk of the tree, at most tryfs's DEPTH (8) deep
            # as the Rust's, under the symbol Tryst gives Fs::walk for the
            # windows (`Fs.walk$`, not Fs.walk_path_with's).
            recursive={"Fs.walk$": 8},
        ),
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


# What Tryst writes above each function (`# fn NAME, file:line`, `# closure
# SYMBOL, ...`) and its division helpers.
HEADER = re.compile(r"# (?:fn |closure |\S+: DWord )")
LOCAL = re.compile(r"\$[LS]\d+$")  # the translation's own labels
# A conditional branch (not band, bor and the other binary ops), its operands.
BRANCH = re.compile(r"\s*(?:c\.)?b(?:eq|ne|lt|ge|le|gt)z?(?:\.\w+)?\s+(.*)$")
# The three-way branch a match on a Trit writes: its last two are labels.
BRANCH3 = re.compile(r"\s*br3(?:\.\w+)?\s+(.*)$")


def function_labels(text: str, by_header: bool) -> set[str]:
    """The labels that begin a function. In the Rust translation, each label
    that is not a local one ($L1, $S2). Tryst names a function's own labels
    (loops, branches, its return) by its symbol and a suffix ($1, $oob,
    $ret), which an instance's symbol, mangled with its types, can look like
    too: there a function is the label under a header comment."""
    if not by_header:
        return {name for name in LABEL.findall(text) if not LOCAL.search(name)}
    lines = text.splitlines()
    under = (
        LABEL.match(line) for above, line in pairwise(lines) if HEADER.match(above)
    )
    return {m[1] for m in under if m}


def is_function(label: str, names: set[str], by_header: bool) -> bool:
    """Whether a call or jump to label reaches a function, not one of the
    function's own labels. Tryst's calls to the host's assembly are left out:
    the stack leaves room for its largest frame (stack_budget)."""
    return label in names if by_header else not LOCAL.search(label)


def own_labels(text: str, names: set[str]) -> dict[str, set[str]]:
    """The labels each function holds: those between its own and the next
    function's (its loops and its return, and the copies of what the
    compiler inlined into it, which keep their callee's names)."""
    held: dict[str, set[str]] = {}
    current = None
    for m in LABEL.finditer(text):
        if m[1] in names:
            current = m[1]
            held[current] = set()
        elif current is not None:
            held[current].add(m[1])
    return held


def placed(
    line: str,
    call: re.Match | None,
    current: str,
    own: set[str],
    external: frozenset[str],
) -> None:
    """In Tryst's output, a transfer that reaches no function must be to
    the host's assembly or, for a jump or branch, to a label the function
    holds; anything else is a BuildError, since the walk would not count what
    it reaches."""
    if call and call[2] not in external and not (call[1] == "j" and call[2] in own):
        raise BuildError(
            f"{current} {call[1]}s {call[2]}, which is under no header the walk "
            "knows and is no label of the server's assembly"
        )
    two, three = BRANCH.match(line), BRANCH3.match(line)
    operands = (two or three) and (two or three)[1].split("#")[0].split(",")
    for where in (o.strip() for o in (operands or [])[-2 if three else -1 :]):
        if where not in external and where not in own:
            raise BuildError(
                f"{current} branches to {where}, which is none of its own "
                "labels and none of the server's assembly"
            )


def pointer_calls(
    text: str,
    frames: dict[str, int],
    calls: dict[str, set[str]],
    pointers: set[str],
    by_header: bool,
) -> None:
    # A call through a pointer may reach any function whose address the
    # translation writes as data (a dyn's vtable, every entry of a line):
    # count each as its callee. Not seen: a function's address taken with
    # `la`, or (in the Rust translation) a tail call through a register
    # (`jalr zero, 0(reg)`); it has neither today (checked 2026-12-03).
    taken = {
        name
        for line in re.findall(r"^\s*\.tryte\b.*$", text, re.M)
        for name in re.findall(r"\(([\w$.]+)\)", line)
    } & set(frames)
    if by_header and pointers and not taken:
        # Tryst writes no function pointer today: a call through a register
        # that no table names would reach a function the walk cannot find.
        raise BuildError(
            f"{', '.join(sorted(pointers))} call through a register, and no "
            "function's address is written as data for it to reach"
        )
    for f in pointers:
        calls[f] |= taken


def functions(
    text: str, by_header: bool = False, external: frozenset[str] = frozenset()
) -> tuple[dict[str, int], dict[str, set[str]]]:
    """Each function's frame in trytes, and the functions it calls (by_header:
    Tryst's, whose jumps to its own labels are no calls). There a call or jump
    to anything else must be a label of the server's assembly (external), or
    a jump to the function's own label: a function the headers do not name
    would otherwise drop out of the walk, and its frame with it."""
    frames: dict[str, int] = {}
    first: dict[str, int] = {}
    pushed: dict[str, int] = {}
    calls: dict[str, set[str]] = {}
    pointers: set[str] = set()
    names = function_labels(text, by_header)
    held = own_labels(text, names) if by_header else {}
    current = None
    for line in text.splitlines():
        m = LABEL.match(line)
        if m and m[1] in names:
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
        m = re.search(r"\b(call|tail|j)\s+([\w$.]+)", line)
        if m and is_function(m[2], names, by_header):  # a call or a jump to one
            calls[current].add(m[2])
        elif by_header:
            placed(line, m, current, held[current], external)
        # A call through a pointer, and in Tryst's output a tail call through
        # one too, which must also reach a function a table names.
        if re.search(r"\bjalr\s+(?:ra|zero)," if by_header else r"\bjalr\s+ra,", line):
            pointers.add(current)
    pointer_calls(text, frames, calls, pointers, by_header)
    return frames, calls


def assembly_labels(path: Path) -> set[str]:
    """The labels the host's assembly file defines."""
    return set(LABEL.findall(path.read_text()))


def stack_depth(text: str, server: Server) -> tuple[int, list[str]]:
    """The most stack the translation can take from entry down: each
    function's frame (its first addi sp, sp, -N, and the largest after it,
    which makes room for a call's arguments), along its deepest chain of
    calls, a jump to another function counted as a call, and a call through
    a pointer as a call to every function whose address the translation
    writes as data. A function that
    calls itself counts the server's recursive bound times; any other
    recursion is a BuildError."""
    external = frozenset(
        name
        for path in server.asm
        if server.by_header
        for name in assembly_labels(path)
    )
    frames, calls = functions(text, server.by_header, external)
    if server.by_header and server.entry not in frames:
        raise BuildError(
            f"{server.entry}, the server's entry, is under no header the walk "
            "knows: it would count no frame and no call"
        )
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


def tryst_checked(server: Server) -> Server:
    """The server as its Tryst section is checked: the symbols are already
    the server's (the compiler prefixes them), the host's panic hook is
    assembly the stack leaves room for, and the section has its own
    recursion bounds."""
    tryst = server.tryst
    assert tryst is not None, f"{server.name} has no Tryst source"
    return replace(
        server,
        entry=server.prefix + server.entry,
        asm=(*server.asm, *tryst.asm),
        recursive=tryst.recursive,
        by_header=True,
    )


def named_crates(tryst: Tryst, root: Path) -> dict[str, Path]:
    """The crates the section's sources name (`use tryfs::...`, `tryfs::fs::
    Fs`). Only the crates in use are told to the compiler, so that a source
    root that uses none (the tests' scratch ones, which have no tryst/tryfs)
    builds, and so that tryfs's generated layout.tst is written only for a
    source that needs it (ensure_layout)."""
    sources = [p.read_text() for p in (root / tryst.root).parent.rglob("*.tst")]
    return {
        name: path
        for name, path in tryst.crates.items()
        if any(re.search(rf"\b{name}::", text) for text in sources)
    }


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
    run([sys.executable, str(LAYOUT_TOOL), str(layout)])


def build_tryst(name: str, out: Path, root: Path = ROOT) -> Path:
    """The server's Tryst section, from the source root's tryst/, checked as
    the Rust translation is. The compiler runs in the root, so that the
    paths it writes into its comments are the root's own."""
    server = SERVERS[name]
    tryst = server.tryst
    if tryst is None:
        raise BuildError(f"{name} has no Tryst source")
    binary = os.environ.get("DETRYTUS") or shutil.which("detrytus")
    if binary is None:
        raise BuildError(
            "no detrytus command: run tools/install-detrytus, or set DETRYTUS"
        )
    named = named_crates(tryst, root)
    if "tryfs" in named:
        ensure_layout(root)
    crates = [
        arg for crate, path in named.items() for arg in ("--crate", f"{crate}={path}")
    ]
    with tempfile.TemporaryDirectory() as work:
        raw = Path(work) / f"{name}.s"
        command = [binary, "tryst", str(tryst.root), *crates]
        command += ["--section", server.prefix.rstrip("$"), "-S", "-o", str(raw)]
        run(command, cwd=root)
        text = raw.read_text()
    check_stack(text, tryst_checked(server))
    out.write_text(text)
    return out


IMPLS = ("rust", "tryst")


def impl_of(environ: dict[str, str] | os._Environ[str] | None = None) -> str:
    """Which file server the build includes, from FSD_IMPL."""
    environ = os.environ if environ is None else environ
    impl = environ.get("FSD_IMPL") or "tryst"
    if impl not in IMPLS:
        raise BuildError(f"FSD_IMPL is one of {', '.join(IMPLS)}, not {impl}")
    return impl


def write_impl(name: str, impl: str, path: Path | None = None) -> Path:
    """The assembly the server's assembly includes for impl: the Rust
    translation, or the Tryst section with the assembly it needs of the
    host. Written only when it changes, so that the disk, which depends on
    it, is not rebuilt for nothing."""
    server = SERVERS[name]
    tryst = server.tryst
    if tryst is None:
        raise BuildError(f"{name} has no Tryst source")
    files = [server.out] if impl == "rust" else [*tryst.asm, tryst.out]
    path = path or tryst.include
    text = "".join(f'        .include "{f.name}"\n' for f in files)
    if not path.exists() or path.read_text() != text:
        path.write_text(text)
    return path


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "--server", choices=SERVERS, default="fsd", help="which one (default fsd)"
    )
    what = parser.add_mutually_exclusive_group()
    what.add_argument(
        "--tryst", action="store_true", help="build its Tryst section instead"
    )
    parser.add_argument(
        "--tryst-root",
        type=Path,
        default=ROOT,
        help="with --tryst, the directory its tryst/ is in (default: the repository)",
    )
    what.add_argument(
        "--include",
        choices=IMPLS,
        help="write the assembly its assembly includes: the Rust one's, or the Tryst's",
    )
    parser.add_argument(
        "-o", type=Path, help="where (default: the server's out, in its directory)"
    )
    args = parser.parse_args(argv)
    tryst = SERVERS[args.server].tryst
    if (args.tryst or args.include) and tryst is None:
        parser.error(f"{args.server} has no Tryst source")
    try:
        if args.include:
            write_impl(args.server, args.include, args.o)
        elif args.tryst:
            build_tryst(args.server, args.o or tryst.out, args.tryst_root)
        else:
            build(args.server, args.o or SERVERS[args.server].out)
    except BuildError as e:
        print(f"tools/server.py: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
