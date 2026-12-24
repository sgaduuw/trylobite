"""Run every test on a machine with one hart and on one with three, with
the compiled parts of the kernel and servers built afresh first (in
parallel with pytest -n auto, as pytest-xdist runs them); and when
a test finds a disk damaged, keep it, and how to replay the run that
wrote it, in test-failures/ (or $TRYLOBITE_FAILURES)."""

import os
import re
import shlex
import shutil
from datetime import UTC, datetime
from pathlib import Path

import pytest

from tests import kernel
from tools import fs, subset
from tools import kernel as kernel_rust
from tools import server as server_build
from tools.build import BuildError
from tools.fs import FsError

# The modules that take longest, slowest first (a run's --durations shows
# them). Under xdist (pytest -n --dist worksteal) each worker is given a
# contiguous slice of the tests in this order and, when it runs dry, steals
# from the tail of another's queue: so these head the first workers'
# slices, start early, and the many short tests behind them are what the
# others steal. A short list kept by hand, and tests/test_ordering.py
# fails if a name stops being a module; a module missing from it only
# runs in its usual place.
SLOW_FIRST = ("test_ssh", "test_login", "test_harts", "test_boot")

FAILURES = Path(os.environ.get("TRYLOBITE_FAILURES") or kernel.ROOT / "test-failures")


def pytest_configure(config):
    """Build kernel/trykern.s and kernel/kernel-tryst.s, which include/kernel.s
    includes (tools/kernel.py), and the servers' compiled code (tools/server.py:
    servers/fsd/fsd-tryst.s, servers/diskd/diskd-tryst.s,
    servers/netd/netd-tryst.s, servers/ipd/ipd-tryst.s,
    servers/piped/piped-tryst.s, servers/consd/consd-tryst.s and
    servers/init/init-tryst.s from Tryst),
    once, before any test. In a parallel run (pytest -n, pytest-xdist)
    the first process builds them, and every program the tests use (those
    of bin/, sbin/ and tests/, which tests/kernel.py keeps built;
    `prebuild` makes them in parallel), before its workers start, and the
    host tools
    tools/rust/tryfs and tools/rust/subset, which the workers run as
    $TRYFS and $RUST_SUBSET; a worker builds other Rust in a directory of
    its own."""
    worker = os.environ.get("PYTEST_XDIST_WORKER")
    if worker:
        os.environ["TRYLOBITE_RUST_DIR"] = str(fs.rust_work_dir(worker))
        return
    this_shard()  # refuse a wrong one before minutes of building
    try:
        # FSD_CHECKS, as the Makefile reads it: the file server and the kernel's
        # Tryst with their debug asserts, for a run that checks what the
        # shipped ones skip.
        with_checks = bool(os.environ.get("FSD_CHECKS"))
        kernel_rust.build()
        kernel_rust.build_tryst(checks=with_checks)
        for name, server in server_build.SERVERS.items():
            checks = with_checks and name == "fsd"
            server_build.build(name, server.out, checks=checks)
    except BuildError as e:
        pytest.exit(f"cannot build the kernel or a server: {e}", returncode=1)
    if config.getoption("numprocesses", None):
        # Workers inherit $TRYFS and $RUST_SUBSET and never run cargo for
        # the host tools: even with nothing to rebuild, cargo removes
        # target/release/tryfs and links it again, and a worker running it
        # then finds no file (on macOS, rust-subset is killed, -9, by
        # Gatekeeper while it scans the path).
        os.environ["TRYFS"] = fs.tryfs_binary()
        try:
            os.environ["RUST_SUBSET"] = subset.checker_binary()
        except subset.SubsetError as e:
            pytest.exit(f"cannot build rust-subset: {e}", returncode=1)
        try:
            kernel.prebuild(
                [*kernel.bin_sources(), *kernel.own_sources()],
                config.getoption("numprocesses"),
            )
        except FsError as e:
            pytest.exit(f"cannot build the programs: {e}", returncode=1)


def slow_first(items: list) -> None:
    """Move the tests of SLOW_FIRST's modules to the front, in its order,
    keeping every other order (the sort is stable). Nothing is dropped or
    added: only where in the run each test is changes."""
    rank = {name: n for n, name in enumerate(SLOW_FIRST)}
    items.sort(key=lambda item: rank.get(item.path.stem, len(rank)))


def this_shard() -> tuple[int, int] | None:
    """$TRYLOBITE_SHARD, "2/3" for the second of three, or None for the
    whole suite. One that names no shard is refused: it would run too few
    tests, or none, and pass."""
    given = os.environ.get("TRYLOBITE_SHARD")
    if not given:
        return None
    match = re.fullmatch(r"([1-9][0-9]*)/([1-9][0-9]*)", given)
    if match is None or int(match[1]) > int(match[2]):
        raise pytest.UsageError(f"TRYLOBITE_SHARD={given}: not a shard such as 2/3")
    return int(match[1]), int(match[2])


def pytest_collection_modifyitems(config, items):
    """Keep this shard's tests, every nth: a slow module's are spread over
    the shards, and all of them together run each test once. An odd n
    spreads a test's one-hart and three-hart runs too, which alternate.

    Then the slow modules first, only under xdist, where a worker is what
    orders the tests (every worker sorts the same way, as xdist needs): a
    plain `pytest`, with `-x` or `-k`, keeps the files' order."""
    if shard := this_shard():
        items[:] = items[shard[0] - 1 :: shard[1]]
    if hasattr(config, "workerinput"):
        slow_first(items)


@pytest.fixture(autouse=True, params=[1, 3], ids=["1hart", "3harts"])
def harts(request, monkeypatch):
    monkeypatch.setattr(kernel, "HARTS", request.param)
    return request.param


@pytest.hookimpl(hookwrapper=True)
def pytest_runtest_makereport(item, call):
    outcome = yield
    report = outcome.get_result()
    error = call.excinfo.value if call.excinfo else None
    if report.failed and isinstance(error, FsError) and error.disk is not None:
        kept = keep_damaged(item.nodeid, error)
        if kept:
            report.sections.append(("damaged disk", f"kept in {kept}"))


def keep_damaged(nodeid: str, error: FsError) -> Path | None:
    """Copy the damaged disk to FAILURES/<test>/disk.img, with what the
    emulator said (stderr.txt), the image it ran and the input it was
    typed, the disk as the run found it (when the test's last run was
    the one that wrote it), and how to run the machine again
    (replay.txt): the directory, or None without the disk's run."""
    run = kernel.RUNS.get(str(error.disk))
    if run is None or not error.disk.exists():
        return None
    where = FAILURES / re.sub(r"[^\w.-]+", "_", nodeid)
    where.mkdir(parents=True, exist_ok=True)
    shutil.copy(error.disk, where / "disk.img")
    (where / "stderr.txt").write_text(run.stderr)
    args = list(run.args)
    image = Path(args[-1])
    if image.suffix == ".dti" and image.exists():
        shutil.copy(image, where / "image.dti")
        args[-1] = "image.dti"
    if "--input" in args:
        typed = Path(args[args.index("--input") + 1])
        if typed.exists():
            shutil.copy(typed, where / "input.txt")
            args[args.index("--input") + 1] = "input.txt"
    disk = args.index("--disk") + 1
    if run.before is not None:
        (where / "before.img").write_bytes(run.before)
        args[disk] = "copy-of-before.img"
    if "--clock" not in args:
        # The machine read the host's clock: a replay can start its clock
        # at the same second, though not tick for tick.
        args[-1:-1] = ["--clock", str(int(run.started))]
    started = datetime.fromtimestamp(run.started, UTC)
    (where / "replay.txt").write_text(
        f"{error}\n"
        f"The run started at {started:%Y-%m-%d %H:%M:%S.%f} UTC.\n"
        "To run it again here, on a copy of before.img (the run writes to it):\n"
        "  cp before.img copy-of-before.img\n"
        f"  detrytus {shlex.join(args)}\n"
    )
    return where
