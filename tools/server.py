#!/usr/bin/env python3
"""Build the compiled part of a server of the kernel image (docs/kernel.md).

    tools/server.py [--server {fsd,diskd,netd,piped,consd,init,ipd}]
                    [--tryst-root DIR] [--checks] [-o FILE]
                    servers/fsd/fsd-tryst.s from tryst/fsd (the default),
                    servers/diskd/diskd-tryst.s from tryst/diskd,
                    servers/netd/netd-tryst.s from tryst/netd,
                    servers/piped/piped-tryst.s from tryst/piped,
                    servers/consd/consd-tryst.s from tryst/consd,
                    servers/init/init-tryst.s from tryst/init, or
                    servers/ipd/ipd-tryst.s from tryst/ipd

Every server is Tryst, and so is init: `detrytus tryst` builds tryst/fsd,
tryst/diskd and so on as a section (detrytus docs/tryst.md, section 28),
its names under the server's prefix, with the crates it names;
--tryst-root gives it another source root, as the tests do. --checks
builds it with its debug asserts, which any other build leaves out
(`detrytus tryst --checks`, tryst.md section 9), and says so on the
section's first line (CHECKS_LINE). The server's assembly
(servers/fsd/fsd.s and the like) includes the result in its program's
section, after its start code and what it takes of its host. The build
fails if the deepest chain of calls could take more stack than the server
maps at boot (stack_budget).

A program of the image shares the build's one symbol table with the
kernel and every other program (AGENTS.md), so the Tryst compiler gives
every name the section defines the server's prefix (`fs$`). The one name
it leaves bare, tryst_panic, gets the prefix here (own_panic).
"""

from __future__ import annotations

import argparse
import os
import re
import shutil
import sys
import tempfile
from dataclasses import dataclass
from itertools import pairwise
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from tools import fs
from tools.kernel import BuildError, run

ROOT = Path(__file__).resolve().parent.parent


@dataclass(frozen=True)
class TrystServer:
    """A server of the kernel image, in Tryst, built by `detrytus tryst` as a
    section, and what the stack walk needs to check it."""

    name: str
    # Paths relative to the source root (the repository's, unless the tool is
    # given another), so that the comments the compiler writes name them, and
    # the output is the same wherever the checkout is.
    root: Path  # the section's root file
    out: Path  # the compiled code, which the server's assembly includes
    # The crates the compiler is told of (--crate NAME=PATH), each only when
    # the source names it (named_crates).
    crates: dict[str, Path]
    # The root of the compiled code, as the output names it: what the
    # assembly calls.
    entry: str
    prefix: str  # on every name the compiled code defines
    asm: tuple[Path, ...]  # the host's assembly the section calls
    # Functions that call themselves, and how deep they may go: a name is
    # matched as part of the output's symbol.
    recursive: dict[str, int]
    # The stack pages below its own that the server maps at boot
    # (include/layout.s), or None: it has its image's first page alone.
    stack_pages_symbol: str | None


# Each server keeps its assembly and its compiled code in its directory of
# servers/.
SERVERS_DIR = ROOT / "servers"

# What a server names that needs no filesystem: include/layout.s's numbers,
# and the kernel calls the servers share, which name those (named_crates).
SERVER_CRATES = {
    "trysrv": Path("tryst/trysrv/lib.tst"),
    "layout": Path("tryst/tryfs/layout.tst"),
}

SERVERS: dict[str, TrystServer] = {
    # servers/fsd/fsd.s includes fs_sum.s, fs_find.s, fs_tryst.s (the host's
    # tryst_panic and system call) and fs_tcopy.s (the copy and fill).
    "fsd": TrystServer(
        name="fsd",
        root=Path("tryst/fsd/lib.tst"),
        out=SERVERS_DIR / "fsd" / "fsd-tryst.s",
        crates={"tryfs": Path("tryst/tryfs/lib.tst")},
        entry="fs$fsd_main",
        prefix="fs$",
        asm=tuple(
            SERVERS_DIR / "fsd" / f
            for f in ("fsd.s", "fs_sum.s", "fs_find.s", "fs_tryst.s", "fs_tcopy.s")
        ),
        # The mount's walk of the tree, at most tryfs's DEPTH (8) deep, under
        # the symbol Tryst gives Fs::walk for the windows (`Fs.walk$`, not
        # Fs.walk_path_with's).
        recursive={"Fs.walk$": 8},
        stack_pages_symbol="FS_STACK_PAGES",
    ),
    # servers/diskd/diskd.s has all the section takes of its host.
    "diskd": TrystServer(
        name="diskd",
        root=Path("tryst/diskd/lib.tst"),
        out=SERVERS_DIR / "diskd" / "diskd-tryst.s",
        crates=SERVER_CRATES,
        entry="dk$diskd_main",
        prefix="dk$",
        asm=(SERVERS_DIR / "diskd" / "diskd.s",),
        recursive={},
        stack_pages_symbol=None,
    ),
    # servers/netd/netd.s too.
    "netd": TrystServer(
        name="netd",
        root=Path("tryst/netd/lib.tst"),
        out=SERVERS_DIR / "netd" / "netd-tryst.s",
        crates=SERVER_CRATES,
        entry="nt$netd_main",
        prefix="nt$",
        asm=(SERVERS_DIR / "netd" / "netd.s",),
        recursive={},
        stack_pages_symbol=None,
    ),
    # servers/piped/piped.s too.
    "piped": TrystServer(
        name="piped",
        root=Path("tryst/piped/lib.tst"),
        out=SERVERS_DIR / "piped" / "piped-tryst.s",
        crates=SERVER_CRATES,
        entry="pp$piped_main",
        prefix="pp$",
        asm=(SERVERS_DIR / "piped" / "piped.s",),
        recursive={},
        stack_pages_symbol=None,
    ),
    # servers/consd/consd.s too.
    "consd": TrystServer(
        name="consd",
        root=Path("tryst/consd/lib.tst"),
        out=SERVERS_DIR / "consd" / "consd-tryst.s",
        crates=SERVER_CRATES,
        entry="cn$consd_main",
        prefix="cn$",
        asm=(SERVERS_DIR / "consd" / "consd.s",),
        recursive={},
        stack_pages_symbol=None,
    ),
    # servers/init/init.s too.
    "init": TrystServer(
        name="init",
        root=Path("tryst/init/lib.tst"),
        out=SERVERS_DIR / "init" / "init-tryst.s",
        crates=SERVER_CRATES,
        entry="init$init_main",
        prefix="init$",
        asm=(SERVERS_DIR / "init" / "init.s",),
        recursive={},
        stack_pages_symbol=None,
    ),
    # servers/ipd/ipd.s too: its start code and all it takes of its host.
    "ipd": TrystServer(
        name="ipd",
        root=Path("tryst/ipd/lib.tst"),
        out=SERVERS_DIR / "ipd" / "ipd-tryst.s",
        crates={**SERVER_CRATES, "octets": Path("tryst/octets/lib.tst")},
        entry="ip$ipd_main",
        prefix="ip$",
        asm=(SERVERS_DIR / "ipd" / "ipd.s",),
        recursive={},
        stack_pages_symbol="IP_STACK_PAGES",
    ),
}

LABEL = re.compile(r"^([A-Za-z_$.][\w$.]*):", re.M)
NAME = re.compile(r"[A-Za-z_$.][\w$.]*")


def asm_leaf(texts: list[str]) -> int:
    """The largest frame any function of the assembly takes, each label a
    function (functions(), not by_header): the frame walk sees only the
    section, and these functions are its leaves (they call nothing back;
    the server's main, which calls the entry, takes no frame)."""
    return max((n for t in texts for n in functions(t)[0].values()), default=0)


# What Tryst writes above each function (`# fn NAME, file:line`, `# closure
# SYMBOL, ...`) and its division helpers.
HEADER = re.compile(r"# (?:fn |closure |\S+: DWord )")
# A conditional branch (not band, bor and the other binary ops), its operands.
BRANCH = re.compile(r"\s*(?:c\.)?b(?:eq|ne|lt|ge|le|gt)z?(?:\.\w+)?\s+(.*)$")
# The three-way branch a match on a Trit writes: its last two are labels.
BRANCH3 = re.compile(r"\s*br3(?:\.\w+)?\s+(.*)$")


def function_labels(text: str, by_header: bool) -> set[str]:
    """The labels that begin a function. In hand-written assembly, each label
    (asm_leaf). Tryst names a function's own labels (loops, branches, its
    return) by its symbol and a suffix ($1, $oob, $ret), which an
    instance's symbol, mangled with its types, can look like too: there a
    function is the label under a header comment."""
    if not by_header:
        return set(LABEL.findall(text))
    lines = text.splitlines()
    under = (
        LABEL.match(line) for above, line in pairwise(lines) if HEADER.match(above)
    )
    return {m[1] for m in under if m}


def is_function(label: str, names: set[str], by_header: bool) -> bool:
    """Whether a call or jump to label reaches a function, not one of the
    function's own labels. Tryst's calls to the host's assembly are left out:
    the stack leaves room for its largest frame (stack_budget)."""
    return label in names if by_header else True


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
    # section writes as data (every entry of a `.tryte` line): count each
    # as its callee. Not seen: a function's address taken with `la`.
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
        # one too, which must also reach a function a table names (what
        # asm_leaf reads takes only frames from here).
        if re.search(r"\bjalr\s+(?:ra|zero)," if by_header else r"\bjalr\s+ra,", line):
            pointers.add(current)
    pointer_calls(text, frames, calls, pointers, by_header)
    return frames, calls


def assembly_labels(path: Path) -> set[str]:
    """The labels the host's assembly file defines."""
    return set(LABEL.findall(path.read_text()))


def stack_depth(text: str, server: TrystServer) -> tuple[int, list[str]]:
    """The most stack the section can take from entry down: each
    function's frame (its first addi sp, sp, -N, and the largest after it,
    which makes room for a call's arguments), along its deepest chain of
    calls, a jump to another function counted as a call, and a call through
    a pointer as a call to every function whose address the section
    writes as data. A function that
    calls itself counts the server's recursive bound times; any other
    recursion is a BuildError."""
    external = frozenset(name for path in server.asm for name in assembly_labels(path))
    frames, calls = functions(text, True, external)
    if server.entry not in frames:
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
# section calls (fs_find's word today), which the frame walk over
# the section cannot see. System calls take none of the user stack
# (kernel/trap.s switches to the process record), and the server
# catches no signals, so nothing else goes below it.
def stack_budget(server: TrystServer) -> int:
    """The trytes of stack the server has for the section's frames."""
    leaf = asm_leaf([p.read_text() for p in server.asm])
    symbol = server.stack_pages_symbol
    pages = 0 if symbol is None else fs.L[symbol]
    return 9840 + pages * fs.PAGE - leaf


def check_stack(text: str, server: TrystServer) -> int:
    """The section's deepest chain of calls, in trytes; a BuildError
    naming it if it could take more stack than the server has."""
    depth, chain = stack_depth(text, server)
    budget = stack_budget(server)
    if depth > budget:
        raise BuildError(
            f"{server.name} may take {depth} trytes of stack, more than "
            f"{budget}: {' -> '.join(chain)}"
        )
    return depth


def named_crates(server: TrystServer, root: Path) -> dict[str, Path]:
    """The crates the section's sources name (`use tryfs::...`, `tryfs::fs::
    Fs`). Only the crates in use are told to the compiler, so that a source
    root that uses none (the tests' scratch ones, which have no tryst/tryfs)
    builds, and so that tryfs's generated layout.tst is written only for a
    source that needs it (ensure_layout). A crate in use may name another
    in its root file, which server.crates lists after it."""
    sources = [p.read_text() for p in (root / server.root).parent.rglob("*.tst")]
    named = {}
    for name, path in server.crates.items():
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


def own_panic(text: str, server: TrystServer) -> str:
    """The section with its panics sent to its own host's tryst_panic, under
    the server's prefix. The compiler calls it by its bare name, which the
    image's one symbol table could give to one server only: every other's
    panic would jump to that one's address, in a process that has other code
    there."""
    return re.sub(
        r"(?<![\w$.])tryst_panic(?![\w$.])", f"{server.prefix}tryst_panic", text
    )


def build(name: str, out: Path, root: Path = ROOT, checks: bool = False) -> Path:
    """The server's Tryst section, written to out, from the source root's
    tryst/, its stack checked, with its debug asserts if checks. The
    compiler runs in the root, so that the paths it writes into its
    comments are the root's own."""
    server = SERVERS[name]
    binary = os.environ.get("DETRYTUS") or shutil.which("detrytus")
    if binary is None:
        raise BuildError(
            "no detrytus command: run tools/install-detrytus, or set DETRYTUS"
        )
    named = named_crates(server, root)
    if "tryfs" in named or "layout" in named:
        ensure_layout(root)
    crates = [
        arg for crate, path in named.items() for arg in ("--crate", f"{crate}={path}")
    ]
    with tempfile.TemporaryDirectory() as work:
        raw = Path(work) / f"{server.name}.s"
        command = [binary, "tryst", str(server.root), *crates]
        command += ["--section", server.prefix.rstrip("$"), "-S", "-o", str(raw)]
        command += ["--checks"] if checks else []
        run(command, cwd=root)
        text = own_panic(raw.read_text(), server)
    check_stack(text, server)
    out.write_text(f"{CHECKS_LINE}\n{text}" if checks else text)
    return out


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "--server", choices=SERVERS, default="fsd", help="which one (default fsd)"
    )
    parser.add_argument(
        "--tryst-root",
        type=Path,
        help="the directory the server's tryst/ is in (default: the repository)",
    )
    parser.add_argument(
        "--checks",
        action="store_true",
        help="build the server's debug asserts in",
    )
    parser.add_argument(
        "-o", type=Path, help="where (default: the server's out, in its directory)"
    )
    args = parser.parse_args(argv)
    out = args.o or SERVERS[args.server].out
    try:
        build(args.server, out, args.tryst_root or ROOT, args.checks)
    except BuildError as e:
        print(f"tools/server.py: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
