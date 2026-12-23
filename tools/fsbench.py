#!/usr/bin/env python3
"""Count the file server's steps on #201's three workloads, net of a
boot on the same disk:

    tools/fsbench.py [OUT] [-- detrytus run options ...]

- create: a guest program (tools/fsbench/main.rs) makes 2,000 empty
  files in /c, an empty directory;
- ls: `ls` of /many, 2,000 empty files the host tool made, to a file;
- lookups: the guest program stats 1,000 of /many's names, chosen by a
  fixed sequence.

Each runs the tree's shell.s (its kernel and file server) on a disk of
its own, made here the same way in every tree: 729 blocks, /bin/sh,
/bin/ls and /bin/fsbench, an /etc/init that starts nothing, and /many.
The net count is the run's steps less those of the same boot running
`fsbench` with no arguments, which exits at once. A run is one hart
with a fixed entropy seed and clock and no JIT, as tools/benchmark.py's,
so its count is the same every time; options after `--` go to `detrytus
run` and win over these (`-- --seed 7`). The create run's disk is kept
in OUT, if given, with what `ls /c` printed. DETRYTUS names the binary,
else `detrytus` on the PATH. #220 measured with this harness (its plan,
stage 0), then kept outside the tree; #222 committed it.
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

try:
    from tools import fs
except ImportError:  # run as a script: tools/ is on the path, not the repository
    import fs  # type: ignore[no-redef]

ROOT = Path(__file__).resolve().parent.parent

BLOCKS = 729
MANY = 2_000
LOOKUPS = 1_000
SEED = 1958
CLOCK = 1767225600
# What init starts: no server but those it needs to read this, so that
# nothing but the workload and the shell runs (servers/init/init.s).
INIT = "# fsbench: nothing but the shell\n"
WORKLOADS = {
    "create": f"fsbench create /c {MANY}\n",
    "ls": "ls /many > /out\n",
    "lookups": f"fsbench lookup /many {LOOKUPS}\n",
}
BASE = "fsbench\n"


def disk(path: Path) -> None:
    """The workloads' disk, at path."""
    made = fs.Filesystem.new(BLOCKS)
    image = fs.kernel(ROOT / "shell.s")
    made.set_boot(fs.boot_image(image), fs.boot_entry(image))
    made.mkdir("bin")
    programs = {fs.program_name(p): p for p in fs.program_sources(ROOT / "bin")}
    for source in (programs["sh"], programs["ls"], ROOT / "tools/fsbench/main.rs"):
        made.write_trytes(f"bin/{fs.program_name(source)}", fs.built(source))
    made.mkdir("etc")
    made.write("etc/init", INIT)
    made.mkdir("c")
    made.mkdir("many")
    empty = path.with_name("empty")
    empty.write_bytes(b"")
    made.batch([("put", f"/many/n{k:04}", str(empty)) for k in range(MANY)])
    made.save(path)


def run_args(detrytus: str, image: Path, typed: Path, options: list[str]) -> list[str]:
    """A workload's detrytus run; options given win over its own."""
    argv = [detrytus, "run", str(ROOT / "shell.s"), "--disk", str(image)]
    argv += ["--input", str(typed), "--stats", "--max-steps", "10000000000"]
    argv += ["--ram-pages", "6561", "--no-jit"]
    for flag, default in (("--seed", SEED), ("--clock", CLOCK), ("--harts", 1)):
        if flag not in options:
            argv += [flag, str(default)]
    return argv + options


def steps(
    detrytus: str, image: Path, script: str, options: list[str]
) -> tuple[int, str]:
    """The steps of a run of shell.s on image, typing script then exit,
    and what it printed."""
    typed = image.with_suffix(".in")
    typed.write_text(script + "exit\n")
    argv = run_args(detrytus, image, typed, options)
    done = subprocess.run(argv, capture_output=True, text=True)
    found = re.search(r"detrytus: (\d+) steps", done.stderr)
    if done.returncode != 0 or not found:
        sys.stdout.write(done.stdout)
        sys.stderr.write(done.stderr)
        raise SystemExit(f"fsbench: the run of {script.strip()!r} did not finish")
    return int(found.group(1)), done.stdout


def main() -> int:
    args = sys.argv[1:]
    options = args[args.index("--") + 1 :] if "--" in args else []
    named = args[: args.index("--")] if "--" in args else args
    out = Path(named[0]) if named else None
    detrytus = os.environ.get("DETRYTUS") or shutil.which("detrytus")
    if not detrytus:
        print("fsbench: no detrytus: run tools/install-detrytus", file=sys.stderr)
        return 2
    with tempfile.TemporaryDirectory() as tmp:
        made = Path(tmp, "made.img")
        disk(made)
        base_image = Path(tmp, "base.img")
        shutil.copy(made, base_image)
        base, _ = steps(detrytus, base_image, BASE, options)
        print(f"boot (fsbench alone): {base:,} steps")
        for name, script in WORKLOADS.items():
            image = Path(tmp, f"{name}.img")
            shutil.copy(made, image)
            n, printed = steps(detrytus, image, script, options)
            after = fs.Filesystem.load(image)  # checked as it loads
            if name == "create":
                ok = len(after.listdir("/c")) == MANY and f"create {MANY}" in printed
            elif name == "ls":
                ok = len(after.read("/out").splitlines()) == MANY
            else:
                ok = f"lookup {LOOKUPS}" in printed
            if not ok:
                sys.stdout.write(printed)
                print(f"fsbench: {name} did not do its work", file=sys.stderr)
                return 1
            print(f"{name}: {n - base:,} steps")
            if name == "create" and out is not None:
                out.mkdir(parents=True, exist_ok=True)
                shutil.copy(image, out / "create.img")
                listing = "".join(f"{n}\n" for n, _ in after.listdir("/c"))
                (out / "create-ls.txt").write_text(listing)
    return 0


if __name__ == "__main__":
    sys.exit(main())
