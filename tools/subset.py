#!/usr/bin/env python3
"""Hold the tree to the Rust subset (docs/rust-subset.md) with a ratchet.

    tools/subset.py            compare the tree with its baseline; exit 1 on
                               any file that is over it, or under it (lower
                               the baseline, so the gain stays)
    tools/subset.py --update   lower the baseline: counts that fell, entries
                               that reached 0; it never raises or adds
    tools/subset.py --init     write the baseline once, from the tree as it
                               is; refused when the file exists

The checker is tools/rust/subset, which parses each file and prints one
line per violation. This driver picks the files, applies EXEMPT, and
compares the counts per (file, rule) with tools/rust-subset-baseline.txt.
It also refuses trynum's `debug` feature under `[dependencies]`.
"""

import os
import re
import shutil
import subprocess
import sys
import tomllib
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BASELINE = ROOT / "tools" / "rust-subset-baseline.txt"
# tools/fsbench is a guest program, built for detrytus and run inside the
# system by tools/fsbench.py, so it follows the subset as bin/ does; the
# rest of tools/ runs on the host.
SCOPE_DIRS = ("kernel/rust", "crates", "lib", "servers", "bin", "sbin", "tools/fsbench")
# The suite's own programs: tests/NAME.rs, built for detrytus and run inside
# the system. The owner's rule (2026-12-06) is that in-system tests follow
# the subset, so these are checked although they sit under a tests/ path.
GUEST_TEST_PROGRAM = re.compile(r"tests/[^/]+\.rs")

_CRYPTO = (
    "converts at a crates.io cryptography crate's interface "
    "(spec: The cryptography boundary)"
)

_TRYNUM = (
    "the ternary types' own implementation (docs/rust-subset.md, the integer rule)"
)

# Files the subset's rules do not apply to, with the rules and the reason.
# The cryptography entries are files that call a crates.io cryptography
# crate themselves (a `use` or a path call, not a name in a string or
# comment); callers of trycrypto, such as tryssh, follow the subset.
EXEMPT: dict[str, tuple[frozenset[str], str]] = {
    "kernel/rust/trykern/src/random.rs": (frozenset({"int-binary"}), _CRYPTO),
    "crates/trycrypto/src/lib.rs": (frozenset({"int-binary"}), _CRYPTO),
    "crates/trycrypto/src/password.rs": (frozenset({"int-binary"}), _CRYPTO),
    # trycrypto's bytes and lengths again, as Tryst passes them.
    "lib/tryst-password.rs": (frozenset({"int-binary"}), _CRYPTO),
    # A cargo build script runs on the host, never on detrytus: host-only
    # code is exempt from the integer rules and follows the rest.
    "crates/trystd/build.rs": (
        frozenset({"int-binary"}),
        "host-only build script (spec: Checker scope)",
    ),
    "crates/tryfs/src/mem.rs": (
        frozenset({"int-binary"}),
        'host-only module, lib.rs declares it under #[cfg(feature = "std")]',
    ),
    **{
        f"crates/trynum/src/{name}.rs": (frozenset({"int-binary"}), _TRYNUM)
        for name in (
            "lib",
            "sys",
            "trit",
            "tryte",
            "word",
            "dword",
            "binary",
            "float",
            "float_host",
            "decimal",
        )
    },
}

CRATE = Path(__file__).resolve().parent / "rust" / "subset"
_binary: list[str] = []

OVER = "outside the Rust subset (docs/rust-subset.md)"
TRYNUM_DEBUG = (
    "trynum's `debug` feature belongs under [dev-dependencies] only "
    "(docs/rust-subset.md, Debug)"
)
UNDER = "lower the baseline (uv run python tools/subset.py --update)"

HEADER = """\
# The Rust subset's baseline (docs/rust-subset.md): how many violations of
# each rule each file has today. tests/test_rust_subset.py fails when a count
# rises or a file or rule appears that is not here; the ratchet only turns
# one way.
#
# To lower it after a fix, run: uv run python tools/subset.py --update
# That lowers counts and drops entries that reached 0. Raise a count by
# hand only with the reason stated in the pull request, where review sees
# it; otherwise fix the code, or exempt the file in tools/subset.py with
# a reason.
#
# PATH<TAB>RULE<TAB>COUNT
"""

Counts = dict[tuple[str, str], int]


class SubsetError(Exception):
    pass


# `#[cfg(COND)]`, any further attributes, then `[pub[(..)]] mod NAME;`.
_GATED_MOD = re.compile(
    r"#\[cfg\((?P<cond>[^\]]*)\)\]\s*(?:#\[[^\]]*\]\s*)*"
    r"(?:pub(?:\([a-z]+\))?\s+)?mod\s+(?P<name>\w+)\s*;"
)


def _test_only(cond: str) -> bool:
    """Whether a cfg condition holds only in a test build: `test`, or an
    `all(...)` with `test` among its terms. `any(test, ...)` also holds
    outside tests, and `not(test)` never in them."""
    cond = cond.strip()
    if cond == "test":
        return True
    if not (cond.startswith("all(") and cond.endswith(")")):
        return False
    terms, depth, term = [], 0, ""
    for c in cond[4:-1]:
        depth += (c == "(") - (c == ")")
        if c == "," and depth == 0:
            terms.append(term.strip())
            term = ""
        else:
            term += c
    terms.append(term.strip())
    return "test" in terms


def _test_modules(path: str, source: str) -> list[str]:
    """Module paths (file stem, no `.rs`) that `path` declares under a
    test-only cfg: test code by its declaration, not by its name."""
    here = Path(path)
    base = (
        here.parent
        if here.name in ("lib.rs", "main.rs", "mod.rs")
        else here.with_suffix("")
    )
    return [
        (base / m["name"]).as_posix()
        for m in _GATED_MOD.finditer(source)
        if _test_only(m["cond"])
    ]


def scope_files(root: Path = ROOT) -> list[str]:
    """The tracked .rs files the subset covers: SCOPE_DIRS, without host
    test files (`*_tests.rs`, `tests.rs`, a `tests/` directory inside them)
    or module files a `mod` declaration gates on a test-only cfg
    (`crates/tryfs`'s `power.rs`), with the modules under them; and the
    guest test programs, the top-level `tests/*.rs`."""
    done = subprocess.run(
        ["git", "ls-files", "*.rs"],
        cwd=root,
        capture_output=True,
        text=True,
        check=True,
    )
    tracked = done.stdout.splitlines()
    # tools/fs.py builds a program from its file and the directory of
    # modules beside it, so tests/NAME/ belongs to tests/NAME.rs.
    guests = {
        p[: -len(".rs")] + "/" for p in tracked if GUEST_TEST_PROGRAM.fullmatch(p)
    }
    found = []
    for path in tracked:
        parts = path.split("/")
        if GUEST_TEST_PROGRAM.fullmatch(path) or any(
            path.startswith(g) for g in guests
        ):
            found.append(path)
            continue
        if not any(path.startswith(d + "/") for d in SCOPE_DIRS):
            continue
        if (
            "tests" in parts[:-1]
            or parts[-1] == "tests.rs"
            or parts[-1].endswith("_tests.rs")
        ):
            continue
        found.append(path)
    gated = [
        m for path in found for m in _test_modules(path, (root / path).read_text())
    ]
    return sorted(
        path
        for path in found
        if not any(path == f"{m}.rs" or path.startswith(f"{m}/") for m in gated)
    )


def trynum_debug(root: Path = ROOT) -> list[str]:
    """One message per in-scope Cargo.toml that enables trynum's `debug`
    feature under `[dependencies]` (also `[target.*.dependencies]`, and
    trynum renamed with `package`). The `cfg_attr` that gates Debug is
    invisible to the checker, and this feature would put Debug into code
    built for detrytus; only `[dev-dependencies]` may enable it. A
    crate that sets `debug` through its own [features] is not seen."""
    done = subprocess.run(
        ["git", "ls-files", "Cargo.toml", "*/Cargo.toml"],
        cwd=root,
        capture_output=True,
        text=True,
        check=True,
    )
    msgs = []
    for path in done.stdout.splitlines():
        if not any(path.startswith(d + "/") for d in SCOPE_DIRS):
            continue
        try:
            manifest = tomllib.loads((root / path).read_text())
        except tomllib.TOMLDecodeError as e:
            raise SubsetError(f"{path}: {e}") from None
        tables = [manifest.get("dependencies", {})]
        tables += [
            t.get("dependencies", {}) for t in manifest.get("target", {}).values()
        ]
        for deps in tables:
            for name, spec in deps.items():
                if not isinstance(spec, dict):
                    continue
                if spec.get("package", name) == "trynum" and "debug" in spec.get(
                    "features", []
                ):
                    msgs.append(f"{path}: {TRYNUM_DEBUG}")
    return msgs


def checker_binary() -> str:
    """The checker: $RUST_SUBSET, or built with cargo (once a run; cargo
    rebuilds it only when its crate changed)."""
    if not _binary:
        given = os.environ.get("RUST_SUBSET")
        if given:
            _binary.append(given)
        else:
            cargo = shutil.which("cargo")
            if cargo is None:
                raise SubsetError(
                    "no cargo to build tools/rust/subset with (or set RUST_SUBSET)"
                )
            done = subprocess.run(
                [cargo, "build", "--release", "--quiet"],
                cwd=CRATE,
                capture_output=True,
                text=True,
            )
            if done.returncode:
                raise SubsetError(f"building tools/rust/subset: {done.stderr.strip()}")
            _binary.append(str(CRATE / "target" / "release" / "rust-subset"))
    return _binary[0]


def violations(files: list[str], root: Path = ROOT) -> Counts:
    """Violations per (path, rule), after EXEMPT."""
    if not files:
        return {}
    done = subprocess.run(
        [checker_binary(), *files],
        cwd=root,
        capture_output=True,
        text=True,
    )
    if done.returncode:
        raise SubsetError(
            done.stderr.strip() or f"rust-subset exited {done.returncode}"
        )
    counts: Counter[tuple[str, str]] = Counter()
    for line in done.stdout.splitlines():
        path, _, rule = line.split("\t")
        if rule not in EXEMPT.get(path, (frozenset(), ""))[0]:
            counts[(path, rule)] += 1
    return dict(counts)


# The path defaults are looked up at call time, not bound at definition,
# so a caller (or a test) that points BASELINE elsewhere is obeyed.


def read_baseline(path: Path | None = None) -> Counts:
    """The baseline's counts. A missing file, or a line that is not
    PATH<TAB>RULE<TAB>COUNT (a merge conflict's markers, say), is a
    SubsetError naming the line."""
    path = path or BASELINE
    try:
        text = path.read_text()
    except FileNotFoundError:
        raise SubsetError(f"{path}: no baseline (write one with --init)") from None
    counts: Counts = {}
    for n, line in enumerate(text.splitlines(), 1):
        if not line or line.startswith("#"):
            continue
        fields = line.split("\t")
        if len(fields) != 3 or not fields[2].isdigit():
            raise SubsetError(
                f"{path}: line {n}: not PATH<TAB>RULE<TAB>COUNT: {line!r}"
            )
        file, rule, count = fields
        if (file, rule) in counts:
            raise SubsetError(f"{path}: line {n}: {file} {rule} is listed twice")
        counts[(file, rule)] = int(count)
    return counts


def write_baseline(counts: Counts, path: Path | None = None) -> None:
    lines = [f"{file}\t{rule}\t{n}\n" for (file, rule), n in sorted(counts.items())]
    (path or BASELINE).write_text(HEADER + "".join(lines))


def compare(found: Counts, baseline: Counts) -> list[str]:
    msgs = []
    for file, rule in sorted(found.keys() | baseline.keys()):
        n = found.get((file, rule), 0)
        m = baseline.get((file, rule), 0)
        if n > m:
            msgs.append(f"{file}: {rule}: {n}, baseline {m}: {OVER}")
        elif n < m:
            msgs.append(f"{file}: {rule}: {n}, baseline {m}: {UNDER}")
    return msgs


def update(found: Counts, baseline: Counts) -> Counts:
    """The lowered baseline. Raises if any count would rise or appear."""
    worse = [
        f"{file}: {rule}: {n}, baseline {baseline.get((file, rule), 0)}"
        for (file, rule), n in sorted(found.items())
        if n > baseline.get((file, rule), 0)
    ]
    if worse:
        raise SubsetError(
            "the baseline only shrinks, but these are over it:\n" + "\n".join(worse)
        )
    return {key: n for key, n in found.items() if n > 0}


def main(argv: list[str]) -> int:
    if argv not in ([], ["--update"], ["--init"]):
        print(__doc__, file=sys.stderr)
        return 2
    try:
        if argv == ["--init"] and BASELINE.exists():
            raise SubsetError(f"{BASELINE} exists; use --update to lower it")
        found = violations(scope_files())
        if argv == ["--init"]:
            write_baseline(found)
            print(f"wrote {len(found)} entries")
            return 0
        baseline = read_baseline()
        if argv == ["--update"]:
            lowered = update(found, baseline)
            write_baseline(lowered)
            changes = [
                f"{file}: {rule}: {m} -> {lowered.get((file, rule), 0)}"
                for (file, rule), m in sorted(baseline.items())
                if lowered.get((file, rule), 0) < m
            ]
            for msg in changes:
                print(msg)
            print(f"{len(changes)} entries lowered")
            return 0
        msgs = compare(found, baseline) + trynum_debug()
    except SubsetError as e:
        print(f"subset: {e}", file=sys.stderr)
        return 2
    for msg in msgs:
        print(msg)
    return 1 if msgs else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
