#!/usr/bin/env python3
"""Time the emulator on a fixed piece of work: three Rust programs in a
pipeline sorting 10,000 lines on the shell's disk.

    tools/benchmark.py DISK [detrytus run options ...]

DISK is a disk built by `make` (it is copied, not changed). The words
are the same every run (a fixed seed), and so are the machine's entropy
and real-time clock (--seed, --clock), so the step count is too: a
change to the emulator that changes it has changed what the machine
does, not just how fast. Without them the machine reads the host's
random source and clock, and on more than one hart the count moves.
Extra options go to `detrytus run`, such as --no-jit, --harts N or
--ram-pages N, and win over the benchmark's own. DETRYTUS names the
binary, else `detrytus` on the PATH.

With --threads the harts run on host threads, and there is no step count:
the benchmark reports the instructions retired, in all and by hart (and
those compiled, when detrytus says), and detrytus' own wall time. They move
from run to run with the host's clock and scheduling, so only wall time
compares; the `wc` line is the check that the work was done. Rounds mode
has a step bound as its guard against a hang (--max-steps, which --threads
refuses); either mode ends at TIMEOUT seconds of wall time.
"""

from __future__ import annotations

import os
import random
import re
import shutil
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LINES = 10_000
COMMAND = "rsort < words | tee sorted | rsort -r -u | wc"
SEED = 1958  # the entropy CSR's stream
CLOCK = 1767225600  # the real-time clock starts at 2026-01-01 00:00 UTC,
# when the disk's files were stamped (tools/fs.py's BUILD_TIME, #304)
TIMEOUT = 900  # seconds of wall time, in either mode (a hung run's end)


def words() -> str:
    rng = random.Random(1958)  # the year of the first Setun
    letters = "abcdefghijklmnopqrstuvwxyz"
    lines = (
        "".join(rng.choice(letters) for _ in range(rng.randint(3, 10)))
        for _ in range(LINES)
    )
    return "\n".join(lines) + "\n"


def run_args(detrytus: str, image: Path, script: Path, options: list[str]) -> list[str]:
    """The benchmark's detrytus run; options given win over its own."""
    argv = [detrytus, "run", str(ROOT / "shell.s"), "--disk", str(image)]
    argv += ["--input", str(script), "--stats"]
    if "--threads" not in options:  # which refuses it: there are no rounds
        argv += ["--max-steps", "10000000000"]
    for flag, default in (
        ("--ram-pages", 6561),
        ("--seed", SEED),
        ("--clock", CLOCK),
    ):
        if flag not in options:
            argv += [flag, str(default)]
    return argv + options


@dataclass(frozen=True)
class Measure:
    """What a run's --stats line says: the steps of a rounds run, or the
    instructions retired under --threads, with detrytus' own wall time and
    the per-hart counts (instret, and compiled when detrytus gives them)."""

    unit: str
    count: int
    wall: float | None = None
    instret: dict[int, int] = field(default_factory=dict)
    compiled: dict[int, int] = field(default_factory=dict)


def hart_counts(text: str) -> dict[int, int]:
    """`0:12 -1:34` as {0: 12, -1: 34}."""
    return {int(h): int(n) for h, n in re.findall(r"(-?\d+):(\d+)", text)}


def measure(stderr: str) -> Measure | None:
    """The run's --stats line: rounds' `detrytus: N steps, exit 0`, or
    threads' `detrytus: S s, exit 0, instret 0:N -1:N`, which may go on
    with more fields of the same shape (`compiled 0:N -1:N`) and is read
    by their names, so one this does not know is passed over."""
    found = re.search(r"detrytus: (\d+) steps", stderr)
    if found:
        return Measure("steps", int(found.group(1)))
    line = re.search(r"^detrytus: ([\d.]+) s, exit -?\d+(.*)$", stderr, re.M)
    if not line:
        return None
    fields = {
        name: hart_counts(counts)
        for name, counts in re.findall(r"(\w+) ((?:-?\d+:\d+ ?)+)", line.group(2))
    }
    instret = fields.get("instret", {})
    return Measure(
        "instructions retired",
        sum(instret.values()),
        float(line.group(1)),
        instret,
        fields.get("compiled", {}),
    )


def report(got: Measure, seconds: float) -> list[str]:
    """The lines the benchmark prints for a run of `seconds` host seconds.
    Rounds' is one line, which people compare against as it stands."""
    rate = got.count / seconds / 1e6
    if got.unit == "steps":
        return [
            f"{got.count:,} steps in {seconds:.1f} s: {rate:.1f} million steps a second"
        ]
    lines = [
        f"{got.count:,} {got.unit} in {seconds:.1f} s: {rate:.1f} million a second"
        f" (detrytus: {got.wall:.3f} s)"
    ]
    for name, counts in (("per hart", got.instret), ("compiled", got.compiled)):
        if counts:
            lines.append(
                f"  {name}: " + " ".join(f"{h}:{n:,}" for h, n in counts.items())
            )
    return lines


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    disk, options = Path(sys.argv[1]), sys.argv[2:]
    detrytus = os.environ.get("DETRYTUS") or shutil.which("detrytus")
    if not detrytus:
        print("benchmark: no detrytus: run tools/install-detrytus", file=sys.stderr)
        return 2
    with tempfile.TemporaryDirectory() as tmp:
        image = Path(tmp, "bench.img")
        text, script = Path(tmp, "words"), Path(tmp, "in")
        shutil.copy(disk, image)
        text.write_text(words())
        subprocess.run([ROOT / "tools/fs.py", "put", image, text, "words"], check=True)
        script.write_text(f"{COMMAND}\nexit\n")
        argv = run_args(detrytus, image, script, options)
        start = time.perf_counter()
        try:
            done = subprocess.run(argv, capture_output=True, text=True, timeout=TIMEOUT)
        except subprocess.TimeoutExpired as late:
            for part in (late.stdout, late.stderr):
                sys.stderr.write(
                    part.decode(errors="replace")
                    if isinstance(part, bytes)
                    else part or ""
                )
            print(f"benchmark: no end in {TIMEOUT} s", file=sys.stderr)
            return 1
        seconds = time.perf_counter() - start
    got = measure(done.stderr)
    counts = re.search(r"^\s*(\d+)\s+(\d+)\s+(\d+)\s*$", done.stdout, re.M)
    if done.returncode != 0 or not got or not counts:
        sys.stdout.write(done.stdout)
        sys.stderr.write(done.stderr)
        print("benchmark: the run did not finish as expected", file=sys.stderr)
        return 1
    print(f"{COMMAND}  ->  wc: {counts.group(0).strip()}")
    print("\n".join(report(got, seconds)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
