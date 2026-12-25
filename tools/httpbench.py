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

`huge1` and `huge4` fetch huge.bin, 150 MiB (157,286,400 bytes), with 1 and
4 clients. They are opt-in: never in the default workloads, no test builds
the file in memory or on a disk (one streams its bytes through a hash, in
1 MiB pieces, to pin them), and the file is made and put on the disk only
when one is named.
A fetch takes minutes at threads' default device latency (about 0.7 MB/s,
215 s), so a window cannot work: a counted workload has each client fetch
the file `--fetches` times (2; NAME=PATH:CLIENTS:COUNTx for another), with
no warm-up, and its rate is the bytes over the time from the first
request's start to the last one's end. A client waits REQUEST_TIMEOUT
plus the time the clients sharing the guest need at 100 kB/s (patience).
The file needs about 7,991 blocks, which `make`'s 243 do not hold and the
file system cannot grow into: build a disk for it, and httpbench says
what if the one it is given has no room (RoomError):

    make BLOCKS=8400 DISK=disk-huge.img httpbench HTTPBENCH="--workload huge1"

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
from collections.abc import Callable, Iterable, Iterator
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
HUGE = "huge.bin"
SIZES = {
    "small.html": 1024,
    "page.html": 56 * 1024,
    "big.bin": 1_476_822,
    HUGE: 150 * 1024 * 1024,  # opt-in: not in the default file set
}
FETCHES = 2  # what each client of a huge workload fetches, by default
WORKLOADS = {  # name: path, clients, seconds (and fetches, for a counted one)
    "small": ("/small.html", 8, 10.0),
    "big1": ("/big.bin", 1, 5.0),
    "big4": ("/big.bin", 4, 5.0),
    "huge1": ("/huge.bin", 1, 0.0, FETCHES),
    "huge4": ("/huge.bin", 4, 0.0, FETCHES),
}
DEFAULT_WORKLOADS = ["small"]  # huge is never among them: it is opt-in
REQUEST_TIMEOUT = 30.0  # seconds a client waits on one answer
SLOWEST = 100_000.0  # bytes a second a counted workload's patience allows for
MARGIN_BLOCKS = 16  # blocks past a disk's files for the services and the tree
IDLE_REUSE = 1.0  # seconds idle after which a kept connection is not trusted
STDERR_TAIL = 2000  # characters of detrytus' stderr kept with a failed run


class RunError(Exception):
    """A run that is not a measurement. `stderr` is the end of what
    detrytus wrote, when it is known."""

    stderr = ""


class WedgedError(RunError):
    """A boot that did not come to answer in its bound (issue #313)."""


class ExitedError(RunError):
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


def huge_chunks(size: int | None = None, chunk: int = 1 << 20) -> Iterator[bytes]:
    """The bytes of huge.bin in pieces, from the fixed seed (used by the
    tests, which hash all 150 MiB without holding it). A chunk a
    multiple of 4 bytes gives the same stream as huge_bytes does in one
    piece (the generator hands out 32 bits at a time), so a digest can be
    taken without holding 150 MiB."""
    rng = random.Random(SEED)
    left = SIZES[HUGE] if size is None else size
    while left > 0:
        piece = min(chunk, left)
        yield rng.randbytes(piece)
        left -= piece


def huge_bytes(size: int | None = None) -> bytes:
    return random.Random(SEED).randbytes(SIZES[HUGE] if size is None else size)


def file_set(names: list[str] | None = None) -> dict[str, bytes]:
    """The files the measurements fetch, name to bytes, from a fixed seed:
    two pages of text and a large binary. huge.bin (150 MiB, its own
    stream of the seed) is made only when named."""
    rng = random.Random(SEED)  # the year of the first Setun
    made = {
        "small.html": html(rng, "small", SIZES["small.html"]),
        "page.html": html(rng, "page", SIZES["page.html"]),
        "big.bin": rng.randbytes(SIZES["big.bin"]),
    }
    if names and HUGE in names:
        made[HUGE] = huge_bytes()
    return {n: made[n] for n in (names or made)}


def files_for(workloads: Iterable[tuple], wanted: list[str] | None) -> list[str]:
    """The files the disk is to hold: `wanted` (else the three that are
    always made), and huge.bin if a workload fetches it, and only then."""
    names = list(wanted or ["small.html", "page.html", "big.bin"])
    if any(w[1] == f"/{HUGE}" for w in workloads) and HUGE not in names:
        names.append(HUGE)
    return names


# -- the disk for huge --------------------------------------------------------


class RoomError(Exception):
    """A disk with too few free blocks for the files a run would put on it."""


def data_blocks(size: int) -> int:
    """The blocks a file of `size` bytes takes: a tryte a byte, a page of
    trytes a block (measured: 1,000 pages of a file took 1,000 blocks)."""
    return -(-size // fs.PAGE)


def room_blocks(info: dict) -> int:
    """The blocks a change may take: the free ones, less the reserve only a
    change that frees space may take."""
    return len(info["free"]) - info["reserve"]


def reserve_for(blocks: int) -> int:
    """The blocks tryfs keeps back on a filesystem of `blocks`: RESERVE_BLOCKS
    (27), or a share of a small one (fs.rs: min(RESERVE_BLOCKS, blocks /
    RESERVE_SHARE)), so 9 on make's 243 and 27 from 729 up."""
    return min(fs.L["RESERVE_BLOCKS"], blocks // fs.L["RESERVE_SHARE"])


def blocks_to_build(info: dict, sizes: dict[str, int]) -> int:
    """BLOCKS for a disk that holds what this one does and the files too.
    The reserve is that of the disk to be built, which depends on its
    size, so the count is found by taking it again until it holds."""
    used = info["blocks"] - len(info["free"])
    need = used + sum(data_blocks(n) for n in sizes.values()) + MARGIN_BLOCKS
    blocks = need
    while blocks < need + reserve_for(blocks):
        blocks = need + reserve_for(blocks)
    return blocks


def check_room(info: dict, sizes: dict[str, int]) -> None:
    """RoomError, saying what to build, if the files do not fit. The
    default disk (make's 243 blocks) holds a megabyte or two; the file
    system cannot grow, so a disk for huge is built big: `make
    BLOCKS=N DISK=disk-huge.img httpbench HTTPBENCH=...`."""
    need = sum(data_blocks(n) for n in sizes.values()) + MARGIN_BLOCKS
    if need > room_blocks(info):
        raise RoomError(
            f"the disk has room for {room_blocks(info)} blocks, the files need "
            f"{need}: build a disk for them, make BLOCKS="
            f"{blocks_to_build(info, sizes)} DISK=disk-huge.img httpbench"
        )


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


def parse_workload(text: str, fetches: int | None = None) -> tuple:
    """A preset's name, or NAME=PATH:CLIENTS:SECONDS: name, path, clients
    and seconds. A counted workload (huge1, huge4, or NAME=PATH:CLIENTS:Nx,
    N fetches a client) has the count after a seconds of 0.0: name, path,
    clients, 0.0, N. `fetches` sets the count of a counted preset."""
    if fetches is not None and fetches < 1:
        raise ValueError(f"workload {text!r}: fetches must be at least 1")
    if text in WORKLOADS:
        got = (text, *WORKLOADS[text])
        return (*got[:4], fetches) if len(got) == 5 and fetches else got
    name, sep, spec = text.partition("=")
    try:
        path, clients, last = spec.rsplit(":", 2)
        if sep and name and path.startswith("/"):
            if last.endswith("x"):
                count = int(last[:-1])
                if count >= 1:
                    return name, path, int(clients), 0.0, count
            else:
                return name, path, int(clients), float(last)
    except ValueError:
        pass
    raise ValueError(
        f"workload {text!r}: one of {', '.join(WORKLOADS)},"
        " or NAME=PATH:CLIENTS:SECONDS, or NAME=PATH:CLIENTS:COUNTx"
    )


@dataclass(frozen=True)
class Settings:
    settle: float = 3.0
    warmup: float = 3.0
    ready_bound: float = 60.0
    attempts: int = 3
    workloads: tuple[tuple, ...] = (parse_workload("small"),)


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
    expected: int = 0  # requests a counted load is to answer (0: a window)


LOG_CAP = 100  # errors kept with their times; the counts are all of them


class ClosedError(Exception):
    """The server closed the connection before a byte of its reply."""


class TruncatedHeadError(Exception):
    """A reply's head ended, at the end of the stream, with no blank line."""


@dataclass
class Phase:
    """The counters of the phase being measured, and when it began. The
    warm-up and the measured phase are one run on the same connections:
    the boundary (a Gate) swaps in a new Phase's numbers and nothing
    reconnects."""

    out: Load = field(default_factory=Load)
    began: float = 0.0  # the loop's clock
    cpu: float = 0.0

    def start(self, now: float) -> None:
        self.out, self.began = Load(), now
        self.cpu = time.process_time()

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
    """What an error was, for the counts. An error of the connection is
    told by whether it had served a request already (`reused`), as httpd's
    giving up a kept connection is not a refusal of a fresh one. A timeout
    is not tagged: failed() looks for it by name."""
    state = "reused" if reused else "fresh"
    if isinstance(why, ClosedError):
        return f"closed, {state}"
    if isinstance(why, asyncio.IncompleteReadError):
        return "short body"
    if isinstance(why, TruncatedHeadError | IndexError | ValueError):
        return "bad head"  # cut off, or a status line or length that is not one
    if isinstance(why, TimeoutError):
        return "TimeoutError"
    if isinstance(why, OSError):
        return f"{type(why).__name__}, {state}"
    return type(why).__name__


class Gate:
    """Where the clients meet at the end of the warm-up: each finishes its
    request in flight and waits, and the last to arrive starts the measured
    phase. No request is then credited to a phase it began before."""

    def __init__(self, n: int, phase: Phase, loop: asyncio.AbstractEventLoop):
        self.left, self.phase, self.loop = n, phase, loop
        self.open = asyncio.Event()

    async def arrive(self) -> None:
        self.left -= 1
        if self.left == 0:
            self.phase.start(self.loop.time())
            self.open.set()
        else:
            await self.open.wait()

    def abandon(self) -> None:
        """A client that cannot arrive: release the others, so none waits
        for it (its error is raised by the gather)."""
        self.open.set()


class Client:
    """One keep-alive client: a connection kept for the next request, a new
    one when the server has closed it."""

    def __init__(
        self, port: int, path: str, phase: Phase, patience: float | None = None
    ):
        self.port, self.phase = port, phase
        self.patience = patience  # seconds to a reply; None is REQUEST_TIMEOUT
        self.request = f"GET {path} HTTP/1.1\r\nHost: localhost\r\n\r\n".encode()
        self.writer: asyncio.StreamWriter | None = None
        self.reader: asyncio.StreamReader | None = None
        self.reused = False  # whether this connection has served a request
        self.idle_since = 0.0  # the loop's clock when its last reply ended

    def drop(self) -> None:
        if self.writer is not None:
            self.writer.close()
        self.reader = self.writer = None

    def stale(self) -> None:
        """Drop a connection idle past IDLE_REUSE: httpd closes one idle
        past its keepalive, and a client that waited at the gate for the
        slowest has been idle that long. The reconnect is not an error."""
        if asyncio.get_running_loop().time() - self.idle_since > IDLE_REUSE:
            self.drop()

    async def fetch(self) -> tuple[int, bytes, bool]:
        """One request: the status, the body, and whether the server is
        closing the connection."""
        wait = self.patience or REQUEST_TIMEOUT
        if self.writer is None or self.reader is None:
            self.reader, self.writer = await asyncio.wait_for(
                asyncio.open_connection("127.0.0.1", self.port), wait
            )
            self.reused = False
        self.writer.write(self.request)
        status, length, closing = await asyncio.wait_for(read_head(self.reader), wait)
        body = await asyncio.wait_for(self.reader.readexactly(length), wait)
        self.reused = True
        self.idle_since = asyncio.get_running_loop().time()
        return status, body, closing

    async def once(self) -> None:
        """One request, its outcome to the phase current when it ends."""
        loop = asyncio.get_running_loop()
        began = loop.time()
        try:
            status, body, closing = await self.fetch()
        except (
            TimeoutError,
            OSError,
            ValueError,
            IndexError,
            EOFError,
            ClosedError,
            TruncatedHeadError,
        ) as why:
            self.phase.error(kind_of(why, self.reused), loop.time())
            self.drop()
            await asyncio.sleep(0.01)  # not a hot loop on a refused port
            return
        if status == 200:
            self.phase.out.requests += 1
            self.phase.out.body_bytes += len(body)
            self.phase.out.latencies.append(loop.time() - began)
        else:
            self.phase.error(f"status {status}", loop.time())
        if closing:
            self.drop()

    async def work(self, until: Callable[[], float]) -> None:
        """Requests, one after another, while the loop's clock is short of
        until()."""
        loop = asyncio.get_running_loop()
        while loop.time() < until():
            await self.once()


async def client(
    port: int, path: str, phase: Phase, seconds: float, warm_end: float, gate
) -> None:
    """Until `warm_end` a client's requests are the warm-up's; it then
    waits at the gate, and after that works for `seconds` of the measured
    phase, on the same connection."""
    me = Client(port, path, phase)
    try:
        if gate is not None:
            await me.work(lambda: warm_end)
            await gate.arrive()
            me.stale()
        await me.work(lambda: phase.began + seconds)
    except BaseException:
        if gate is not None:
            gate.abandon()
        raise
    finally:
        me.drop()


async def drive(
    port: int, path: str, n: int, seconds: float, warmup: float = 0.0
) -> Load:
    loop = asyncio.get_running_loop()
    phase = Phase()
    phase.start(loop.time())
    gate = Gate(n, phase, loop) if warmup > 0 else None
    warm_end = phase.began + warmup
    await asyncio.gather(
        *(client(port, path, phase, seconds, warm_end, gate) for _ in range(n))
    )
    out = phase.out
    # On the clock the clients stop by, so never short of `seconds`.
    out.seconds = loop.time() - phase.began
    out.cpu = time.process_time() - phase.cpu
    return out


@dataclass
class Span:
    """From the first request's start to the last one's end, on the loop's
    clock: the time a counted workload's rate is over."""

    first: float | None = None
    last: float | None = None

    def begin(self, now: float) -> None:
        self.first = now if self.first is None else min(self.first, now)

    def end(self, now: float) -> None:
        self.last = now if self.last is None else max(self.last, now)

    @property
    def seconds(self) -> float:
        if self.first is None or self.last is None:
            return 0.0
        return self.last - self.first


def patience(clients: int, size: int) -> float:
    """Seconds a client of a counted workload waits on a reply: the
    REQUEST_TIMEOUT, and the time `clients` sharing the guest need for
    `size` bytes at SLOWEST. 30 s is for a page; the body of 150 MiB takes
    minutes."""
    return REQUEST_TIMEOUT + clients * size / SLOWEST


async def count_client(
    port: int, path: str, phase: Phase, fetches: int, wait: float, span: Span
) -> None:
    """`fetches` requests, one after another, on one connection."""
    me = Client(port, path, phase, wait)
    loop = asyncio.get_running_loop()
    try:
        for _ in range(fetches):
            span.begin(loop.time())
            await me.once()
            span.end(loop.time())
    finally:
        me.drop()


async def drive_count(port: int, path: str, n: int, fetches: int, size: int) -> Load:
    loop = asyncio.get_running_loop()
    phase, span = Phase(), Span()
    phase.start(loop.time())
    wait = patience(n, size)
    await asyncio.gather(
        *(count_client(port, path, phase, fetches, wait, span) for _ in range(n))
    )
    out = phase.out
    out.seconds = span.seconds
    out.expected = n * fetches
    out.cpu = time.process_time() - phase.cpu
    return out


def load_count(
    port: int, path: str, clients: int, fetches: int, size: int | None = None
) -> Load:
    """`clients` keep-alive clients fetching `path` `fetches` times each, no
    warm-up: the load's seconds are from the first request's start to the
    last one's end. `size` (bytes, else that of the file the path names) sets
    how long a client waits (patience)."""
    if size is None:
        size = SIZES.get(path.lstrip("/"), 0)
    return asyncio.run(drive_count(port, path, clients, fetches, size))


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
    row = {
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
    if got.expected:  # a counted run; a windowed row keeps its old fields
        row["expected"] = got.expected
    return row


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
            for name, path, n, seconds, *counted in settings.workloads:
                if counted:  # no warm-up: a window of minutes, not seconds
                    got = load_count(port, path, n, counted[0])
                else:
                    warm = 0.0 if path in warmed else settings.warmup
                    warmed.add(path)
                    got = load(port, path, n, seconds, warm)
                rows.append(row_of(got, name, path, n))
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
        if row.get("expected") and (
            row["errors"] or row["requests"] != row["expected"]
        ):
            return FailedError(
                f"{row['workload']}: {row['requests']} of {row['expected']} "
                f"fetches answered, {row['errors']} errors"
            )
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
    p.add_argument(
        "--fetches",
        type=int,
        metavar="N",
        help=f"what each client of huge1 or huge4 fetches ({FETCHES})",
    )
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


def files_on_disk(
    disk: Path, workloads: Iterable[tuple], files: str | None
) -> list[str] | None:
    """The files to put on the disk, or None, said on stderr, if they do
    not fit. Only huge.bin can outgrow a disk made by `make`, so only it
    is looked at."""
    names = files_for(workloads, files.split(",") if files else None)
    if HUGE not in names:
        return names
    try:
        check_room(fs.Filesystem.load(disk).info(), {n: SIZES[n] for n in names})
    except RoomError as why:
        print(f"httpbench: {why}", file=sys.stderr)
        return None
    return names


def the_plan(
    detrytus: str,
    configs: list[tuple[str, list[str]]],
    common: list[str],
    baseline: str,
    control: str | None,
) -> tuple[list[str], dict[str, tuple[str, list[str], str]]]:
    """The names of what a round runs, and for each its binary, options and
    kind: the configurations, and the control (the baseline's options on
    the --control binary) if there is one."""
    names = [n for n, _ in configs]
    plan = {n: (detrytus, o + common, "main") for n, o in configs}
    if control:
        names.append("control")
        plan["control"] = (control, dict(configs)[baseline] + common, "control")
    return names, plan


def split_argv(argv: list[str]) -> tuple[list[str], list[str]]:
    """Our options, and what follows `--`, which goes to every detrytus run."""
    if "--" not in argv:
        return argv, []
    at = argv.index("--")
    return argv[:at], argv[at + 1 :]


def main(argv: list[str] | None = None) -> int:
    ours, common = split_argv(sys.argv[1:] if argv is None else argv)
    args = parser().parse_args(ours)
    detrytus = os.environ.get("DETRYTUS") or shutil.which("detrytus")
    if not detrytus:
        print("httpbench: no detrytus: run tools/install-detrytus", file=sys.stderr)
        return 2
    try:
        configs = [parse_config(c) for c in args.config] or [("run", [])]
        workloads = tuple(
            parse_workload(w, args.fetches) for w in args.workload or DEFAULT_WORKLOADS
        )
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
    names, plan = the_plan(detrytus, configs, common, baseline, args.control)
    rows: list[dict] = []
    with tempfile.TemporaryDirectory() as tmp, args.out.open("a") as out:

        def emit(row: dict) -> None:
            rows.append(row)
            out.write(json.dumps(row) + "\n")
            out.flush()

        master = Path(tmp, "master.img")
        wanted = files_on_disk(args.disk, workloads, args.files)
        if wanted is None:
            return 2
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
