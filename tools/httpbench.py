#!/usr/bin/env python3
"""Measure httpd under concurrent load, from the host, on detrytus:

    tools/httpbench.py DISK [options] [-- detrytus run options ...]

DISK is a disk built by `make` (it is copied, not changed). A run is:

1. the disk copied, httpd and dhcp enabled on it (httpd's shipped config
   plus recheck=86400, as detrytus-site runs it), and a fixed file set put
   in /var/www with tools/fs.py's www: small.html (1 KB), page.html
   (56 KB) and big.bin (1,476,822 bytes), made from a fixed seed;
2. `detrytus run --live --stats --net user --forward PORT:80 --disk COPY`
   with the options given, stdin held open, PORT a free one;
3. a settle delay (--settle, 3 s), then a poll for GET /small.html to
   answer 200, bounded at 60 s. A connection early in boot can wedge the
   forward or the guest's listener for good, cause not found (issue
   https://github.com/sgaduuw/trylobite/issues/313), so none is made
   before the settle. A boot that does not answer is a wedge, and a run
   that fails after (nonzero exit, no --stats line, a workload with no
   request answered, a timed-out request) is "failed": each is a line of
   its own and is run again (--attempts), never averaged in. A process
   that exits before it answers is "exited" and is not run again;
4. for each workload N concurrent keep-alive clients, a warm-up of
   --warmup seconds first (JIT, httpd's cache; the first workload of a
   path), then a fixed time, on the same connections: the counters start
   again at the boundary and nothing reconnects;
5. stdin closed, so the shell exits and the machine powers off, and the
   --stats line read: steps in rounds, wall time and the per-hart
   instructions retired (and compiled, if detrytus says) under --threads.

A workload is a preset name, `small` (small.html, 8 clients, 10 s), `big1`
(big.bin, 1 client, 5 s) or `big4` (big.bin, 4 clients, 5 s), or
NAME=PATH:CLIENTS:SECONDS. --workload may be given more than once; the
default is `small`. Each run reports requests a second, MB a second, the
median and 99th percentile of latency, errors, and the CPU time of
detrytus (RUSAGE_CHILDREN, the whole run) and of this client.

A matrix, to compare configurations on a host whose speed moves:

    tools/httpbench.py disk.img --rounds 7 --baseline rounds1 \\
        --config rounds1= --config threads1='--threads --harts 1' \\
        --config threads1n='--threads --device-latency none' \\
        --control /path/to/the/same/commit/built/elsewhere

Each --config is NAME=OPTIONS for detrytus run (options after `--` go to
every one). Every round runs each configuration once, in a random order
(--seed makes it repeatable), and the control once: the baseline's options
on the --control binary, the same commit built in another place, whose
ratio against the baseline is 1 unless the host's speed moved between the
two runs. The table gives the median of each configuration's own values
and the median of its per-round ratios of requests a second against the
baseline's of the same round, with the rounds it won. Every run, and the
host's core mix, is a JSON line appended to --out (httpbench.jsonl). A run that
wedged, ended before it answered, or failed after (a nonzero exit, no
--stats line, no request answered, a request timed out) is a line of its
own, with the end of detrytus' stderr, and is not in the table. `cpu s`
and `cores` cover the whole run (boot, warm-up, every workload), not one
workload; cores is its CPU time over its wall time.

DETRYTUS names the binary, else `detrytus` on the PATH. #114, stage 5.
"""

from __future__ import annotations

import argparse
import asyncio
import json
import math
import os
import random
import resource
import shlex
import shutil
import socket
import statistics
import subprocess
import sys
import tempfile
import time
from collections import defaultdict
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path

try:
    from tools import benchmark, fs
except ImportError:  # run as a script: tools/ is on the path, not the repository
    import benchmark  # type: ignore[no-redef]
    import fs  # type: ignore[no-redef]

ROOT = Path(__file__).resolve().parent.parent

SEED = 1958  # the file set's bytes
RECHECK = "recheck=86400\n"  # a kept file sent without a look-up for a day
SERVICES = ["dhcp", "httpd"]
READY_PATH = "/small.html"
SIZES = {"small.html": 1024, "page.html": 56 * 1024, "big.bin": 1_476_822}
WORKLOADS = {  # name: path, clients, seconds
    "small": ("/small.html", 8, 10.0),
    "big1": ("/big.bin", 1, 5.0),
    "big4": ("/big.bin", 4, 5.0),
}
REQUEST_TIMEOUT = 30.0  # seconds a client waits on one answer
STDERR_TAIL = 2000  # characters of detrytus' stderr kept with a failed run


class RunError(Exception):
    """A run that is not a measurement. `stderr` is the end of what
    detrytus wrote, when it is known."""

    stderr = ""


class WedgedError(RunError):
    """A boot that did not come to answer in its bound (issue #313)."""


class ExitedError(WedgedError):
    """A process that ended before httpd answered: not a wedge, and not
    run again as one."""


class FailedError(RunError):
    """A run that came up and then did not end as a measurement should: a
    nonzero exit, no --stats line, a workload with no request answered, or
    a request that timed out."""


# -- the file set -------------------------------------------------------------


def html(rng: random.Random, title: str, size: int) -> bytes:
    """A page of exactly `size` bytes of words (so the same every run)."""
    head = f"<!doctype html>\n<html><head><title>{title}</title></head><body>\n"
    tail = "</body></html>\n"
    room = size - len(head) - len(tail)
    line = ""
    text = ""
    while len(text) + len(line) < room:
        line += "".join(rng.choices("abcdefghijklmnopqrstuvwxyz", k=rng.randint(3, 9)))
        line += " "
        if len(line) > 70:
            text += line.rstrip() + "\n"
            line = ""
    text = (text + line)[: room - 1] + "\n"
    return (head + text + tail).encode("ascii")


def file_set(names: list[str] | None = None) -> dict[str, bytes]:
    """The files the measurements fetch, name to bytes, from a fixed seed:
    two pages of text and a large binary."""
    rng = random.Random(SEED)  # the year of the first Setun
    made = {
        "small.html": html(rng, "small", SIZES["small.html"]),
        "page.html": html(rng, "page", SIZES["page.html"]),
        "big.bin": rng.randbytes(SIZES["big.bin"]),
    }
    return {n: made[n] for n in (names or made)}


def prepare_disk(base: Path, dest: Path, files: dict[str, bytes]) -> None:
    """dest: a copy of base with dhcp and httpd enabled (httpd's config
    with recheck), and `files` put in /var/www by tools/fs.py's www."""
    shutil.copy(base, dest)
    share = {f.name: f.read_text() for f in sorted((ROOT / "usr/share/svc").iterdir())}
    image = fs.Filesystem.load(dest)
    fs.put_shipped(image, share, SERVICES)
    fs.put_services(image, {"httpd": fs.enable_text(share["httpd"]) + RECHECK})
    with tempfile.TemporaryDirectory() as tmp:
        for name, data in files.items():
            Path(tmp, name).write_bytes(data)
        fs.put_www(image, Path(tmp))
    image.save(dest)


# -- what is asked for --------------------------------------------------------


def run_args(detrytus: str, port: int, disk: Path, options: list[str]) -> list[str]:
    """The machine's detrytus run: live, on the user-mode network with the
    guest's port 80 forwarded to the host's `port`."""
    argv = [detrytus, "run", "--live", "--stats", "--net", "user"]
    argv += ["--forward", f"{port}:80", "--disk", str(disk)]
    return argv + options


def parse_config(text: str) -> tuple[str, list[str]]:
    """NAME=OPTIONS: a configuration's name and its detrytus options."""
    name, sep, options = text.partition("=")
    if not sep or not name:
        raise ValueError(f"{text!r}: a configuration is NAME=OPTIONS")
    if name == "control":
        raise ValueError("a configuration cannot be named control: --control is")
    return name, shlex.split(options)


def parse_workload(text: str) -> tuple[str, str, int, float]:
    """A preset's name, or NAME=PATH:CLIENTS:SECONDS: name, path, clients
    and seconds."""
    if text in WORKLOADS:
        return (text, *WORKLOADS[text])
    name, sep, spec = text.partition("=")
    try:
        path, clients, seconds = spec.rsplit(":", 2)
        if sep and name and path.startswith("/"):
            return name, path, int(clients), float(seconds)
    except ValueError:
        pass
    raise ValueError(
        f"workload {text!r}: one of {', '.join(WORKLOADS)},"
        " or NAME=PATH:CLIENTS:SECONDS"
    )


@dataclass(frozen=True)
class Settings:
    settle: float = 3.0
    warmup: float = 3.0
    ready_bound: float = 60.0
    attempts: int = 3
    workloads: tuple[tuple[str, str, int, float], ...] = (parse_workload("small"),)


# -- the client ---------------------------------------------------------------


@dataclass
class Load:
    """What the clients did in `seconds` of wall time."""

    requests: int = 0
    errors: int = 0
    kinds: dict[str, int] = field(default_factory=dict)  # errors by what they were
    log: list[tuple[float, str]] = field(default_factory=list)  # (s since start, kind)
    body_bytes: int = 0
    latencies: list[float] = field(default_factory=list)
    seconds: float = 0.0
    cpu: float = 0.0  # this process's, for the load


LOG_CAP = 100  # errors kept with their times; the counts are all of them


class ClosedError(Exception):
    """The server closed the connection before a byte of its reply."""


class TruncatedHeadError(Exception):
    """A reply's head ended, at the end of the stream, with no blank line."""


@dataclass
class Phase:
    """The counters of the phase being measured, and when it began. The
    warm-up and the measured phase are one run on the same connections:
    the boundary swaps in a new Phase's numbers and nothing reconnects."""

    out: Load = field(default_factory=Load)
    began: float = 0.0  # the loop's clock
    wall: float = 0.0
    cpu: float = 0.0

    def start(self, now: float) -> None:
        self.out, self.began = Load(), now
        self.wall, self.cpu = time.perf_counter(), time.process_time()

    def error(self, kind: str, now: float) -> None:
        self.out.errors += 1
        self.out.kinds[kind] = self.out.kinds.get(kind, 0) + 1
        if len(self.out.log) < LOG_CAP:
            self.out.log.append((round(now - self.began, 3), kind))


async def read_head(reader: asyncio.StreamReader) -> tuple[int, int, bool]:
    """A response's status, Content-Length and whether it closes."""
    first = await reader.readline()
    if not first.strip():
        raise ClosedError
    status = int(first.split()[1])
    length, closing = 0, False
    while True:
        raw = await reader.readline()
        if not raw.endswith(b"\n"):  # the stream ended inside the head
            raise TruncatedHeadError
        line = raw.decode("latin-1").strip()
        if not line:
            return status, length, closing
        name, _, value = line.partition(":")
        if name.lower() == "content-length":
            length = int(value)
        elif name.lower() == "connection":
            closing = value.strip().lower() == "close"


def kind_of(why: Exception, reused: bool) -> str:
    """What an error was, for the counts: a connection closed before any
    reply is told by whether it had served a request already."""
    if isinstance(why, ClosedError):
        return "closed, reused" if reused else "closed, fresh"
    if isinstance(why, asyncio.IncompleteReadError):
        return "short body"
    if isinstance(why, TruncatedHeadError):
        return "truncated head"
    return type(why).__name__


async def client(port: int, path: str, stop: float, phase: Phase) -> None:
    """One keep-alive client: requests one after another until `stop`,
    a new connection when the server has closed the old one."""
    loop = asyncio.get_running_loop()
    request = f"GET {path} HTTP/1.1\r\nHost: localhost\r\n\r\n".encode()
    writer: asyncio.StreamWriter | None = None
    reader: asyncio.StreamReader | None = None
    reused = False  # whether this connection has served a request
    while loop.time() < stop:
        began = loop.time()
        try:
            if writer is None or reader is None:
                reader, writer = await asyncio.wait_for(
                    asyncio.open_connection("127.0.0.1", port), REQUEST_TIMEOUT
                )
                reused = False
            writer.write(request)
            status, length, closing = await asyncio.wait_for(
                read_head(reader), REQUEST_TIMEOUT
            )
            body = await asyncio.wait_for(reader.readexactly(length), REQUEST_TIMEOUT)
        except (
            TimeoutError,
            OSError,
            ValueError,
            IndexError,
            EOFError,
            ClosedError,
            TruncatedHeadError,
        ) as why:
            phase.error(kind_of(why, reused), loop.time())
            if writer is not None:
                writer.close()
            reader = writer = None
            await asyncio.sleep(0.01)  # not a hot loop on a refused port
            continue
        reused = True
        if status == 200:
            phase.out.requests += 1
            phase.out.body_bytes += len(body)
            phase.out.latencies.append(loop.time() - began)
        else:
            phase.error(f"status {status}", loop.time())
        if closing:
            writer.close()
            reader = writer = None
    if writer is not None:
        writer.close()


async def drive(
    port: int, path: str, n: int, seconds: float, warmup: float = 0.0
) -> Load:
    loop = asyncio.get_running_loop()
    phase = Phase()
    phase.start(loop.time())
    stop = phase.began + warmup + seconds

    async def boundary() -> None:
        await asyncio.sleep(warmup)
        phase.start(loop.time())  # counters from here; connections kept

    tasks = [client(port, path, stop, phase) for _ in range(n)]
    if warmup > 0:
        tasks.append(boundary())
    await asyncio.gather(*tasks)
    out = phase.out
    out.seconds = time.perf_counter() - phase.wall
    out.cpu = time.process_time() - phase.cpu
    return out


def load(
    port: int, path: str, clients: int, seconds: float, warmup: float = 0.0
) -> Load:
    """`clients` keep-alive clients fetching `path`: `warmup` seconds not
    counted, then `seconds` measured, on the same connections."""
    return asyncio.run(drive(port, path, clients, seconds, warmup))


def percentile(data: list[float], p: float) -> float:
    """The nearest-rank percentile of data (any order); nan for none."""
    if not data:
        return math.nan
    ranked = sorted(data)
    return ranked[max(0, math.ceil(p / 100 * len(ranked)) - 1)]


# -- the machine --------------------------------------------------------------


def free_port() -> int:
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


def get_ok(port: int, path: str, timeout: float) -> bool:
    """Whether a fresh connection's GET of path answers 200 in time."""
    try:
        with socket.create_connection(("127.0.0.1", port), timeout) as s:
            s.settimeout(timeout)
            s.sendall(
                f"GET {path} HTTP/1.1\r\nHost: l\r\nConnection: close\r\n\r\n".encode()
            )
            return s.recv(64).startswith(b"HTTP/1.1 200")
    except OSError:
        return False


def wait_ready(
    port: int,
    process: subprocess.Popen,
    bound: float = 60.0,
    settle: float = 3.0,
    timeout: float = 2.0,
) -> float:
    """Seconds until the guest's httpd answers: nothing is sent for
    `settle` seconds (a connection early in boot can wedge the forward),
    then GET READY_PATH is tried until 200, for `bound` seconds. WedgedError if
    the process has ended or the bound passes."""
    began = time.perf_counter()
    for deadline, polling in ((began + settle, False), (None, True)):
        while True:
            if process.poll() is not None:
                raise ExitedError(
                    f"the process exited ({process.returncode}) before it answered"
                )
            if not polling:
                if time.perf_counter() >= deadline:  # type: ignore[operator]
                    break
                time.sleep(0.05)
                continue
            if get_ok(port, READY_PATH, timeout):
                return time.perf_counter() - began
            if time.perf_counter() - began > settle + bound:
                raise WedgedError(f"not ready in {bound:g} s")
            time.sleep(0.2)
    raise AssertionError("unreachable")  # pragma: no cover


def stats_of(stderr: str) -> dict | None:
    """The --stats line as a plain dict (JSON keys), or None."""
    got = benchmark.measure(stderr)
    if got is None:
        return None
    return {
        "unit": got.unit,
        "count": got.count,
        "wall": got.wall,
        "instret": {str(h): n for h, n in got.instret.items()},
        "compiled": {str(h): n for h, n in got.compiled.items()},
    }


def children_cpu() -> float:
    ru = resource.getrusage(resource.RUSAGE_CHILDREN)
    return ru.ru_utime + ru.ru_stime


def row_of(got: Load, name: str, path: str, clients: int) -> dict:
    seconds = got.seconds or math.nan
    ms = [x * 1000 for x in got.latencies]
    return {
        "workload": name,
        "path": path,
        "clients": clients,
        "requests": got.requests,
        "errors": got.errors,
        "error_kinds": got.kinds,
        "error_log": got.log,
        "rps": got.requests / seconds,
        "mbps": got.body_bytes / seconds / 1e6,
        "p50_ms": percentile(ms, 50),
        "p99_ms": percentile(ms, 99),
        "wall": got.seconds,
        "client_cpu_s": got.cpu,
    }


def one_run(
    detrytus: str, master: Path, options: list[str], settings: Settings
) -> list[dict]:
    """Boot a copy of master under `options`, wait for httpd, run each
    workload, stop the machine: a row for each workload. WedgedError if the
    boot does not come up."""
    with tempfile.TemporaryDirectory() as tmp:
        disk = Path(tmp, "run.img")
        shutil.copy(master, disk)
        port = free_port()
        errfile = Path(tmp, "stderr")
        load_avg = os.getloadavg()[0]
        cpu0 = children_cpu()
        with errfile.open("w") as err:
            process = subprocess.Popen(
                run_args(detrytus, port, disk, options),
                stdin=subprocess.PIPE,
                stdout=subprocess.DEVNULL,
                stderr=err,
            )
        rows: list[dict] = []
        began = time.perf_counter()
        failure: RunError | None = None
        try:
            ready = wait_ready(port, process, settings.ready_bound, settings.settle)
            warmed: set[str] = set()
            for name, path, n, seconds in settings.workloads:
                warm = 0.0 if path in warmed else settings.warmup
                warmed.add(path)
                rows.append(row_of(load(port, path, n, seconds, warm), name, path, n))
        except RunError as why:
            failure = why
        finally:
            if process.stdin:
                process.stdin.close()  # the shell's end of input: it exits
            try:
                process.wait(60)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
        run_wall = time.perf_counter() - began
        cpu = children_cpu() - cpu0
        text = errfile.read_text()
        stats = stats_of(text)
    if failure is None:
        failure = failed(rows, process.returncode, stats)
    if failure is not None:
        failure.stderr = text[-STDERR_TAIL:]
        raise failure
    for row in rows:
        row |= {
            "kind": "run",
            "cpu_s": cpu,
            "run_wall_s": run_wall,
            "ready_s": ready,
            "load_avg": load_avg,
            "exit": process.returncode,
            "stats": stats,
        }
    return rows


def failed(
    rows: list[dict], code: int | None, stats: dict | None
) -> FailedError | None:
    """Why a run that came up is not a measurement, or None. What is
    averaged must have ended as it should."""
    if code != 0:
        return FailedError(f"detrytus exited {code}")
    if stats is None:
        return FailedError("no --stats line")
    for row in rows:
        if row["requests"] == 0:
            return FailedError(f"{row['workload']}: no request was answered")
        if "TimeoutError" in row["error_kinds"]:
            return FailedError(f"{row['workload']}: a request timed out")
    return None


def run_config(
    detrytus: str,
    master: Path,
    name: str,
    options: list[str],
    settings: Settings,
    round_no: int,
    binary: str = "main",
) -> list[dict]:
    """One configuration's rows for a round: its run, again if a boot
    wedged (each wedge is a row of its own, never a measurement)."""
    notes: list[dict] = []
    port_retry = True
    attempt = 0
    while attempt < settings.attempts:
        attempt += 1
        try:
            rows = one_run(detrytus, master, options, settings)
        except RunError as why:
            kind = (
                "exited"
                if isinstance(why, ExitedError)
                else "wedge"
                if isinstance(why, WedgedError)
                else "failed"
            )
            print(f"httpbench: {name}: {kind} ({why})", file=sys.stderr)
            notes.append(
                {
                    "kind": kind,
                    "round": round_no,
                    "config": name,
                    "binary": binary,
                    "attempt": attempt,
                    "why": str(why),
                    "stderr": why.stderr,
                }
            )
            if kind == "exited":
                # Not a wedge, and not run again, except once for a port
                # another process took between free_port and the bind.
                if port_retry and "in use" in why.stderr.lower():
                    port_retry = False
                    attempt -= 1
                    continue
                return notes
            continue
        for row in rows:
            row |= {"round": round_no, "config": name, "binary": binary}
        return notes + rows
    return notes


# -- the matrix ---------------------------------------------------------------


def round_order(names: list[str], seed: int, round_no: int) -> list[str]:
    """The order a round runs its configurations in: random, but the same
    for the same seed and round."""
    return random.Random(f"{seed}:{round_no}").sample(names, len(names))


def label(row: dict) -> str:
    return "control" if row.get("binary") == "control" else row["config"]


def summarize(rows: list[dict], baseline: str) -> dict[str, list[dict]]:
    """Per workload, a line for each configuration (the control last): the
    median of its own values, and the median of its requests-a-second
    ratios against the baseline's run of the same round, with the rounds it
    won. A host's speed moves between rounds, so the ratio is taken inside
    one."""
    runs = [r for r in rows if r.get("kind") == "run"]
    names: dict[str, list[str]] = defaultdict(list)
    for r in runs:
        if label(r) not in names[r["workload"]]:
            names[r["workload"]].append(label(r))
    out: dict[str, list[dict]] = {}
    for workload, labels in names.items():
        mine = [r for r in runs if r["workload"] == workload]
        base = {r["round"]: r["rps"] for r in mine if label(r) == baseline}
        lines = []
        for name in sorted(labels, key=lambda n: n == "control"):
            own = [r for r in mine if label(r) == name]
            ratios = [
                r["rps"] / base[r["round"]]
                for r in own
                if base.get(r["round"]) and name != baseline
            ]
            med = statistics.median
            lines.append(
                {
                    "config": name,
                    "rounds": len(own),
                    "rps": med(r["rps"] for r in own),
                    "mbps": med(r["mbps"] for r in own),
                    "p50_ms": med(r["p50_ms"] for r in own),
                    "p99_ms": med(r["p99_ms"] for r in own),
                    "cpu_s": med(r["cpu_s"] for r in own),
                    "cores": med(r["cpu_s"] / r["run_wall_s"] for r in own),
                    "errors": sum(r["errors"] for r in own),
                    "ratio": 1.0
                    if name == baseline
                    else (med(ratios) if ratios else None),
                    "won": (sum(x > 1 for x in ratios), len(ratios))
                    if ratios
                    else None,
                }
            )
        out[workload] = lines
    return out


def table(summary: dict[str, list[dict]]) -> str:
    """The summary as text, a table for each workload."""
    out: list[str] = []
    head = (
        f"{'config':<14}{'rounds':>7}{'req/s':>9}{'MB/s':>8}{'p50 ms':>9}"
        f"{'p99 ms':>9}{'run cpu s':>10}{'cores':>7}{'err':>5}{'ratio':>8}{'won':>7}"
    )
    for workload, lines in summary.items():
        out += [f"== {workload}", head]
        for s in lines:
            ratio = "-" if s["ratio"] is None else f"{s['ratio']:.2f}"
            won = "-" if s["won"] is None else f"{s['won'][0]}/{s['won'][1]}"
            out.append(
                f"{s['config']:<14}{s['rounds']:>7}{s['rps']:>9.1f}{s['mbps']:>8.2f}"
                f"{s['p50_ms']:>9.1f}{s['p99_ms']:>9.1f}{s['cpu_s']:>10.1f}"
                f"{s['cores']:>7.2f}{s['errors']:>5}{ratio:>8}{won:>7}"
            )
        out.append("")
    return "\n".join(out)


def sysctl(key: str) -> str | None:
    if sys.platform != "darwin":
        return None
    done = subprocess.run(["sysctl", "-n", key], capture_output=True, text=True)
    return done.stdout.strip() if done.returncode == 0 else None


def host_cores(ask: Callable[[str], str | None], cpus: int | None = None) -> str:
    """The host's cores: each performance level and its count where the
    host has levels (macOS, hw.perflevelN), else the core count. A host
    with two speeds is why a measurement is taken in rounds."""
    levels = int(ask("hw.nperflevels") or 0)
    parts = [
        f"{ask(f'hw.perflevel{n}.name')} x{ask(f'hw.perflevel{n}.logicalcpu')}"
        for n in range(levels)
    ]
    return ", ".join(parts) if parts else f"{cpus or os.cpu_count()} cores"


# -- the command --------------------------------------------------------------


def parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        description="Measure httpd under load on detrytus.",
        usage="httpbench.py DISK [options] [-- detrytus run options ...]",
    )
    p.add_argument("disk", type=Path)
    p.add_argument("--config", action="append", default=[], metavar="NAME=OPTIONS")
    p.add_argument("--workload", action="append", default=[], metavar="W")
    p.add_argument("--rounds", type=int, default=1)
    p.add_argument("--baseline", help="the configuration ratios are against")
    p.add_argument("--control", metavar="DETRYTUS", help="a build of the same commit")
    p.add_argument("--out", type=Path, default=Path("httpbench.jsonl"))
    p.add_argument("--seed", type=int, default=int(time.time()))
    p.add_argument("--files", help="only these of the file set, comma separated")
    p.add_argument("--settle", type=float, default=Settings.settle)
    p.add_argument("--warmup", type=float, default=Settings.warmup)
    p.add_argument("--attempts", type=int, default=Settings.attempts)
    return p


def main(argv: list[str] | None = None) -> int:
    argv = sys.argv[1:] if argv is None else argv
    ours, common = (
        (argv[: argv.index("--")], argv[argv.index("--") + 1 :])
        if "--" in argv
        else (argv, [])
    )
    args = parser().parse_args(ours)
    detrytus = os.environ.get("DETRYTUS") or shutil.which("detrytus")
    if not detrytus:
        print("httpbench: no detrytus: run tools/install-detrytus", file=sys.stderr)
        return 2
    try:
        configs = [parse_config(c) for c in args.config] or [("run", [])]
        workloads = tuple(parse_workload(w) for w in args.workload or ["small"])
    except ValueError as why:
        print(f"httpbench: {why}", file=sys.stderr)
        return 2
    baseline = args.baseline or configs[0][0]
    if baseline not in dict(configs):
        print(f"httpbench: no configuration {baseline}", file=sys.stderr)
        return 2
    settings = Settings(
        settle=args.settle,
        warmup=args.warmup,
        attempts=args.attempts,
        workloads=workloads,
    )
    names = [n for n, _ in configs] + (["control"] if args.control else [])
    plan = {n: (detrytus, o + common, "main") for n, o in configs}
    if args.control:
        plan["control"] = (args.control, dict(configs)[baseline] + common, "control")
    rows: list[dict] = []
    with tempfile.TemporaryDirectory() as tmp, args.out.open("a") as out:

        def emit(row: dict) -> None:
            rows.append(row)
            out.write(json.dumps(row) + "\n")
            out.flush()

        master = Path(tmp, "master.img")
        wanted = args.files.split(",") if args.files else None
        prepare_disk(args.disk, master, file_set(wanted))
        emit(
            {
                "kind": "meta",
                "host": {
                    "cores": host_cores(sysctl),
                    "cpus": os.cpu_count(),
                    "platform": sys.platform,
                    "load_avg": os.getloadavg(),
                },
                "detrytus": {"main": detrytus, "control": args.control},
                "configs": {n: o for n, o in configs},
                "common": common,
                "baseline": baseline,
                "workloads": [list(w) for w in workloads],
                "rounds": args.rounds,
                "seed": args.seed,
                "settings": {
                    "settle": settings.settle,
                    "warmup": settings.warmup,
                    "attempts": settings.attempts,
                },
                "time": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
            }
        )
        for round_no in range(1, args.rounds + 1):
            for name in round_order(names, args.seed, round_no):
                binary, options, kind = plan[name]
                label_name = baseline if kind == "control" else name
                for row in run_config(
                    binary, master, label_name, options, settings, round_no, kind
                ):
                    emit(row)
                    if row["kind"] == "run":
                        print(
                            f"round {round_no} {name} {row['workload']}: "
                            f"{row['rps']:.1f} req/s, {row['mbps']:.2f} MB/s, "
                            f"p50 {row['p50_ms']:.1f} ms",
                            file=sys.stderr,
                        )
    print(f"host: {host_cores(sysctl)}; seed {args.seed}; {args.rounds} round(s)")
    summary = summarize(rows, baseline)
    print(table(summary))
    ran = {label(r) for r in rows if r["kind"] == "run"}
    return 0 if ran >= set(names) else 1


if __name__ == "__main__":
    sys.exit(main())
