"""No hand-written assembly multiplies by a power of three it loaded with `li`.

`shi rd, rs, k` is rs x 3^k in one instruction (detrytus isa.md 7.3: a
left shift by n trits is wrap(rs x 3^n), and `mul` gives the low word of
the product, so both wrap alike), with no register for the constant. A
`li t0, 3` and a `mul` is two instructions for it, and on every hot path
that is a step lost (#265). This reads the assembler's own listing, so a
named constant (PAGE, NPROC, a stride) is resolved to the number it is,
and fails for a `mul` that takes a register `li` set to +-3^k (k >= 1)
earlier in the same basic block, however many instructions between.

What the compilers emit (`detrytus ll`: kernel/trykern.s; `detrytus
tryst`: servers/fsd/fsd-tryst.s, servers/diskd/diskd-tryst.s,
servers/netd/netd-tryst.s, servers/ipd/ipd-tryst.s,
servers/piped/piped-tryst.s, servers/consd/consd-tryst.s,
servers/init/init-tryst.s) is not looked at: it is not ours to write, and the
share of it is measured, not guarded
(docs/decisions/2026-12-12-fs-slot-del-by-binary-search-shi-for-a-power-of-3.md).

A constant that is also something else's operand stays: `li t0, 3` that
a `div` reads too is no reason to keep the `mul` on it, so the `mul`
becomes a `shi` and the `li` stays for the `div`.
"""

from __future__ import annotations

import re
import subprocess
from pathlib import Path

import pytest

from tests.kernel import ROOT, detrytus

GENERATED = "@gen"
# What the assembler's listing prints, in fixed columns: the address, 27 trits,
# the instruction as assembled (constants resolved), then its source line.
DISASM, SOURCE = 53, 83
LINE = re.compile(r"^\s*(-?\d+)(?:@(\d+))?\s")
BRANCH = re.compile(r"^(c\.)?b(eq|ne|lt|ge|le|gt)z?(\.\w+)?$")
JUMP = {"jal", "jalr", "c.jal", "c.jalr", "c.j", "c.jr", "tret", "sys", "c.sys"}
ENDS = {"c.j", "c.jr", "tret"}  # control never falls through these
STORES = {"sw", "st", "c.sw", "c.st", "c.swsp", "c.swgp", "swm", "bst", "bstn", "bstnh"}
POWERS = {s * 3**k for k in range(1, 40) for s in (1, -1)}
TAG = re.compile(r"\s*#(\S+:\d+)(?:@gen)?$")
INCLUDE = re.compile(r'^\s*\.include\s+"([^"]+)"', re.M)

# Files that nothing includes, and the preamble each needs to assemble alone.
LIBS = [
    "lib/fs.s",
    "lib/gp.s",
    "lib/ipcalls.s",
    "lib/rust-start.s",
    "lib/start.s",
    "lib/tryst-brk.s",
    "lib/tryst-catch.s",
    "lib/tryst-end-input.s",
    "lib/tryst-notice.s",
    "lib/tryst-rust.s",
    "lib/tryst-start.s",
    "lib/tryst-receive.s",
    "lib/tryst-sys2.s",
    "lib/tryst-thread.s",
    "lib/tryst-write.s",
]
ROOTS = [
    "shell.s",
    "demo.s",
    "tests/crash.s",
    "tests/devprobe.s",
    "tests/adev.s",
    "tests/leaver.s",
    "tests/nomemd.s",
    "tests/orphaner.s",
]
ALONE = LIBS
# Tracked assembly that no root reaches and none is scanned alone: the
# Tryst file server's test image (make tryst-test), which includes the
# compiled tests (tests.s) that only make writes. Its own lines are stubs
# that jump to tryst_panic; its copy and fill are fs_tcopy.s's, scanned.
UNSCANNED = ["tryst/fsd/host.s"]


def regs(operands: str) -> list[str]:
    return [o.strip() for o in operands.split(",")]


def value_of(op: str, args: list[str], known: dict[str, int]) -> int | None:
    """What an instruction that loads a constant (or adds to one) leaves in
    its register: `known` is what the registers hold, or None."""
    try:
        if op == "addi":
            base = 0 if args[1] == "zero" else known.get(args[1])
            return None if base is None else base + int(args[2])
        if op == "c.addi":
            base = known.get(args[0])
            return None if base is None else base + int(args[1])
        if op == "c.li":
            return int(args[1])
        if op == "c.lip":
            return int(args[1])  # the listing shows the page's address
        if op == "lui":
            return int(args[1]) * 3**8
    except ValueError:
        return None
    return None


def instructions(listing: str) -> list[tuple[tuple[int, int], str, list[str], str]]:
    """The listing's instructions: (section, run address), the mnemonic, its
    operands and the source line. Programs load at one run address from
    different places, so a branch's target is in the section of its own,
    which the run address less the load address names."""
    rows = []
    for line in listing.splitlines():
        m = LINE.match(line)
        text = line[DISASM:SOURCE].strip() if m else ""
        if not text:
            continue
        op, _, rest = text.partition(" ")
        section = int(m[1]) - int(m[2]) if m[2] else 0
        args = regs(rest) if rest else []
        rows.append(((section, int(m[1])), op, args, line[SOURCE:].strip()))
    return rows


def targets(rows) -> set[tuple[int, int]]:
    """Where a branch or jump goes: each starts a basic block."""
    found = set()
    for (section, _), op, args, _ in rows:
        jumps = BRANCH.match(op) or op in ("jal", "c.jal", "c.j", "br3")
        if jumps and args[-1].lstrip("-").isdigit():
            found.add((section, int(args[-1])))
    return found


def site(source: str, reg: str, value: int) -> str:
    where = TAG.search(source)
    return f"{where[1] if where else '-'}: {TAG.sub('', source)}  [{reg} = {value}]"


def scan(listing: str) -> list[str]:
    """The `mul`s of a listing that take a power of three `li` loaded in
    the same basic block, as `file:line: source  [reg = value]`."""
    rows = instructions(listing)
    leaders = targets(rows)
    found = []
    known: dict[str, int] = {}
    after_end = True
    for addr, op, args, source in rows:
        if addr in leaders or after_end or source.endswith(GENERATED):
            known = {}
        after_end = op in ENDS or (op == "jalr" and args and args[0] == "zero")
        if source.endswith(GENERATED):
            continue
        if op in ("mul", "c.mul"):
            reads = args[1:] if op == "mul" else args
            found += [
                site(source, r, known[r]) for r in reads if known.get(r) in POWERS
            ]
        if op in JUMP:
            known = {}  # a call or trap clobbers what it likes
        elif not (op in STORES or BRANCH.match(op) or not args):
            copy = op in ("c.mv", "mv")
            v = known.get(args[1]) if copy else value_of(op, args, known)
            if v is None:
                known.pop(args[0], None)
            else:
                known[args[0]] = v
    return found


def includes(path: Path) -> list[Path]:
    return [
        (path.parent / name).resolve() for name in INCLUDE.findall(path.read_text())
    ]


def reachable(roots: list[Path]) -> set[Path]:
    seen: set[Path] = set()
    todo = list(roots)
    while todo:
        path = todo.pop()
        if path in seen:
            continue
        seen.add(path)
        todo += includes(path)
    return seen


def tracked() -> set[Path]:
    out = subprocess.run(
        ["git", "-C", str(ROOT), "ls-files", "*.s"],
        capture_output=True,
        text=True,
        check=True,
    ).stdout.split()
    return {(ROOT / name).resolve() for name in out}


def mirror(where: Path, files: set[Path], own: set[Path]) -> None:
    """Copy `files` under `where` as they sit under the root, each line
    ending in a comment that says where it came from; a line of a file
    that is not ours (generated by detrytus ll or detrytus tryst) says so."""
    for path in files:
        rel = path.relative_to(ROOT)
        target = where / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        tag = "" if path in own else GENERATED
        lines = path.read_text().splitlines()
        target.write_text(
            "\n".join(f"{ln} #{rel}:{n}{tag}" for n, ln in enumerate(lines, 1)) + "\n"
        )


def listing_of(where: Path, name: str) -> str:
    out = where / (name.replace("/", "_") + ".out")
    done = detrytus("asm", str(where / name), "--listing", "-o", str(out))
    assert done.returncode == 0, f"{name}: {done.stderr}"
    return done.stdout


@pytest.fixture(scope="module")
def sources(tmp_path_factory):
    """The whole of the assembly, in a copy whose lines name their file
    and line, and the listings of every top-level file."""
    where = tmp_path_factory.mktemp("shi")
    own = tracked()
    roots = [ROOT / r for r in ROOTS]
    libs = [ROOT / r for r in ALONE]
    files = reachable(roots + libs)
    mirror(where, files, own)
    for lib in ALONE:
        # The program each start file calls: main, or a Tryst program's run
        # or thread.
        tryst = {"lib/tryst-start.s": "prog$run", "lib/tryst-thread.s": "prog$thread"}
        entry = tryst.get(lib, "main")
        text = (ROOT / lib).read_text()
        stub = "" if re.search(r"^main:", text, re.M) else f"{entry}: ret\n"
        (where / f"wrap_{Path(lib).stem}.s").write_text(
            f'        .include "include/layout.s"\n        .include "{lib}"\n{stub}'
        )
    return files, own, where


def test_every_assembly_file_is_scanned(sources):
    """A new .s file must be reachable from a root here, or it escapes."""
    files, own, _ = sources
    unscanned = {(ROOT / name).resolve() for name in UNSCANNED}
    assert unscanned <= own, "an UNSCANNED file is gone: take it out of the list"
    assert own - files - unscanned == set(), sorted(map(str, own - files))


def all_listings(where: Path) -> dict[str, str]:
    names = ROOTS + [f"wrap_{Path(lib).stem}.s" for lib in ALONE]
    return {name: listing_of(where, name) for name in names}


def test_no_li_of_a_power_of_three_feeds_a_mul(sources):
    _, _, where = sources
    sites = []
    for text in all_listings(where).values():
        sites += scan(text)
    assert not sites, "use shi for these:\n" + "\n".join(sorted(set(sites)))


SNIPPET = """
        .include "{layout}"
f:      li    t0, {k}
        mul   t1, a0, t0
        ret
g:      li    t0, 3
        addi  a1, a1, 1
        mul   a0, a0, t0
        ret
h:      li    t0, 3
1:      mul   a0, a0, t0               # a branch target: not known here
        bnez  a1, 1b
        ret
i:      li    t0, 3
        li    t0, 4
        mul   a0, a0, t0
        ret
j:      li    t0, PAGE
        mul   a0, a0, t0
        ret
k:      li    t0, 3
        call  f
        mul   a0, a0, t0
        ret
l:      li    t0, 3
        div   a1, a1, t0
        mul   a2, a2, t0
        ret
"""


def snippet_hits(tmp_path, k: int) -> list[str]:
    src = tmp_path / "s.s"
    src.write_text(SNIPPET.format(layout=ROOT / "include" / "layout.s", k=k))
    done = detrytus("asm", str(src), "--listing", "-o", str(tmp_path / "s.out"))
    assert done.returncode == 0, done.stderr
    return scan(done.stdout)


def values(hits: list[str]) -> list[str]:
    return sorted(h.rsplit("=", 1)[1].strip(" ]") for h in hits)


def test_scan_finds_a_mul_by_a_loaded_power_of_three(tmp_path):
    # f (3^3 = 27), g (not adjacent), j (a named constant, PAGE = 3^9) and
    # l (the li is a div's too, and still the mul's).
    assert values(snippet_hits(tmp_path, 27)) == ["19683", "27", "3", "3"]


def test_scan_leaves_other_constants_alone(tmp_path):
    # f's constant is 4 this time: no power of three. g, j and l are still
    # sites; h (a branch target), i (overwritten) and k (a call) are not.
    assert values(snippet_hits(tmp_path, 4)) == ["19683", "3", "3"]


def test_shi_wraps_as_mul_does() -> None:
    """The premise of every replacement: for a product that does not fit a
    word, `shi rd, x, k` gives what `mul rd, x, 3^k` gives. A word is 27
    trits, so the values include the largest, the smallest, and ones whose
    product is far past either."""
    top = (3**27 - 1) // 2
    values = [0, 1, -1, 7, -7, 12345, -12345, 3**20, -(3**20), 3**25 + 1, top, -top]
    values += [top - 1, 1 - top, 3**26, -(3**26), 3**13 * 5, -(3**13) * 5]
    code = ['        .include "include/layout.s"']
    for n, value in enumerate(values):
        for k in range(1, 10):
            code += [
                f"        li    a0, {value}",
                f"        li    t0, {3**k}",
                "        mul   a1, a0, t0",
                f"        shi   a2, a0, {k}",
                f"        li    t1, {1 + n * 10 + k}",
                "        bne   a1, a2, fail",
            ]
    code += [
        "        li    t1, 0",
        "fail:   li    a0, POWER_PA",
        "        sw    t1, 0(a0)",
    ]
    done = detrytus("run", "--stats", "-", stdin="\n".join(code) + "\n")
    m = re.search(r"detrytus: \d+ steps, exit (-?\d+)", done.stderr)
    assert m, done.stderr
    wrong = int(m[1])
    assert wrong == 0, f"value {values[(wrong - 1) // 10]}, k {(wrong - 1) % 10}"
