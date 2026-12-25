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
it leaves bare, tryst_panic, gets the prefix from tools/build.py (section).
"""

from __future__ import annotations

import argparse
import sys
from dataclasses import dataclass
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from tools import fs
from tools.build import BuildError, section
from tools.stack import Bounds, asm_leaf, stack_depth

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
    # Functions that call themselves, and how deep they may go (tools/stack.py).
    recursive: Bounds
    # The stack pages below its own that the server maps at boot
    # (include/layout.s), or None: it has its image's first page alone.
    stack_pages_symbol: str | None
    # The server's other threads: where each starts, as the output names it,
    # and the include/layout.s symbol for the trytes of stack the server
    # gives it, which its deepest chain of calls must fit.
    threads: tuple[tuple[str, str], ...] = ()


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
        recursive={("Fs.walk$",): 8},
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
        threads=(("ip$sender", "IP_SENDER_STACK"),),  # tryst/ipd/tx.tst
    ),
}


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


def thread_budget(server: TrystServer, symbol: str) -> int:
    """The trytes of stack one of the server's other threads has for the
    section's frames: its stack (symbol, include/layout.s), less what the
    host's deepest leaf takes, as for the first thread."""
    return fs.L[symbol] - asm_leaf([p.read_text() for p in server.asm])


def check_stack(text: str, server: TrystServer) -> int:
    """The section's deepest chain of calls, in trytes; a BuildError
    naming it if it could take more stack than the server has."""
    depth, chain = stack_depth(
        text, [server.entry], server.asm, server.recursive, server.name
    )
    budget = stack_budget(server)
    if depth > budget:
        raise BuildError(
            f"{server.name} may take {depth} trytes of stack, more than "
            f"{budget}: {' -> '.join(chain)}"
        )
    for entry, symbol in server.threads:
        got, path = stack_depth(
            text, [entry], server.asm, server.recursive, server.name
        )
        room = thread_budget(server, symbol)
        if got > room:
            raise BuildError(
                f"{server.name}'s thread {entry} may take {got} trytes of "
                f"stack, more than {room}: {' -> '.join(path)}"
            )
    return depth


def build(name: str, out: Path, root: Path = ROOT, checks: bool = False) -> Path:
    """The server's Tryst section, written to out, from the source root's
    tryst/, its stack checked, with its debug asserts if checks."""
    server = SERVERS[name]
    text = section(server.root, server.prefix, server.crates, root, checks)
    check_stack(text, server)
    out.write_text(text)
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
