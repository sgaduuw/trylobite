"""A TCP peer for the IP server, in Python, with the options a test asks
for: the machine's network device carries each frame as a UDP datagram
to and from this peer (detrytus --net udp:LOCAL,PEER), so the test sees
every segment ipd sends and chooses every one it gets.

The run is live (detrytus --live): a machine whose processes all wait
moves its clock in real time, about a million ticks a second, so ipd's
timeouts (100,000 ticks and up) give the peer time to answer. Running,
the clock still moves a tick a step.

The peer is 10.0.0.9 at 02:00:00:00:00:09, on the machine's network; it
opens the connection, to a port the machine's program listens on, and
takes what comes, acknowledging when the sender pauses: a burst is
acknowledged once it has all arrived, so the octets out at once are
what ipd's view of the window let it send."""

import contextlib
import os
import re
import shutil
import socket
import subprocess
import time
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path

from tests import kernel
from tools import fs

OURS = (10 << 24) + 2  # the IP server's address
PEER = (10 << 24) + 9  # the peer's
MAC = bytes([2, 0, 0, 0, 0, 1])  # the interface's address (detrytus' default)
PEER_MAC = bytes([2, 0, 0, 0, 0, 9])
PORT = 1000  # the peer's port
ISS = 70_000  # the peer's first sequence number
DATAGRAM = 65_536  # more than any frame: a datagram is never cut short
QUIET = 0.03  # seconds with no segment before the peer acknowledges
# ... or, while the window has room for another segment and no FIN has
# come, these: the sender may only have paused. ipd's frames leave from a
# thread of their own (tryst/ipd/tx.tst), and on a loaded host a guest
# thread can wait longer than QUIET for a core, which made the peer
# acknowledge a window ipd was still filling (a flight of 39,664 octets
# of 72,000, 2026-12-25, the whole suite on 10 workers).
SLACK = 0.5
LIMIT = 120  # seconds a run may take
MOD = 1 << 32

F_FIN, F_SYN, F_RST, F_PSH, F_ACK = 1, 2, 4, 8, 16


def checksum(octets: bytes) -> int:
    """The Internet checksum of the octets, an odd last one padded with 0."""
    if len(octets) % 2:
        octets += b"\0"
    total = sum(octets[i] << 8 | octets[i + 1] for i in range(0, len(octets), 2))
    while total > 0xFFFF:
        total = (total & 0xFFFF) + (total >> 16)
    return ~total & 0xFFFF


def pseudo(src: int, dst: int, n: int) -> bytes:
    return src.to_bytes(4) + dst.to_bytes(4) + bytes([0, 6]) + n.to_bytes(2)


@dataclass
class Segment:
    """A segment ipd sent: sequence numbers relative to its first."""

    seq: int
    ack: int
    flags: int
    window: int  # the field, as sent
    data: bytes
    mss: int | None = None  # a SYN's options
    ws: int | None = None

    @property
    def end(self) -> int:
        return self.seq + len(self.data)


def segment_of(frame: bytes, port: int) -> tuple[int, Segment] | None:
    """The TCP segment in frame for the peer's port, with its absolute
    sequence number, or None for anything else. A segment whose checksum
    is wrong fails the test: ipd sends none."""
    if len(frame) < 54 or frame[12:14] != b"\x08\x00" or frame[23] != 6:
        return None
    ihl = (frame[14] & 15) * 4
    total = int.from_bytes(frame[16:18])
    tcp = frame[14 + ihl : 14 + total]
    if int.from_bytes(tcp[2:4]) != PORT or int.from_bytes(tcp[0:2]) != port:
        return None
    assert checksum(pseudo(OURS, PEER, len(tcp)) + tcp) == 0, "a damaged segment"
    off = (tcp[12] >> 4) * 4
    seg = Segment(
        0,
        int.from_bytes(tcp[8:12]),
        tcp[13],
        int.from_bytes(tcp[14:16]),
        bytes(tcp[off:]),
    )
    o = 20
    while o < off:
        kind = tcp[o]
        if kind == 0:
            break
        if kind == 1:
            o += 1
            continue
        n = tcp[o + 1]
        if kind == 2 and n == 4:
            seg.mss = int.from_bytes(tcp[o + 2 : o + 4])
        if kind == 3 and n == 3:
            seg.ws = tcp[o + 2]
        o += max(n, 2)
    return int.from_bytes(tcp[4:8]), seg


def frame_of(
    port: int, seq: int, ack: int, flags: int, window: int, opts=b"", data=b""
):
    """An Ethernet frame to the machine carrying a TCP segment from the
    peer, with options opts (a multiple of 4 octets) and data."""
    hl = 20 + len(opts)
    tcp = bytearray(PORT.to_bytes(2) + port.to_bytes(2) + seq.to_bytes(4))
    tcp += ack.to_bytes(4) + bytes([hl // 4 << 4, flags]) + window.to_bytes(2)
    tcp += bytes(4) + opts + data
    tcp[16:18] = checksum(pseudo(PEER, OURS, len(tcp)) + tcp).to_bytes(2)
    ip = bytearray([0x45, 0]) + (20 + len(tcp)).to_bytes(2) + bytes([0, 0, 0, 0, 64, 6])
    ip += bytes(2) + PEER.to_bytes(4) + OURS.to_bytes(4)
    ip[10:12] = checksum(bytes(ip)).to_bytes(2)
    return MAC + PEER_MAC + b"\x08\x00" + bytes(ip) + bytes(tcp)


def options(mss: int | None, ws: int | None) -> bytes:
    opts = b""
    if mss is not None:
        opts += bytes([2, 4]) + mss.to_bytes(2)
    if ws is not None:
        opts += bytes([1, 3, 3, ws])
    return opts


@dataclass
class Peer:
    """The peer's end of one connection to the machine's port: the SYN's
    options and window field, and what it has seen."""

    wire: socket.socket
    port: int
    mss: int | None = 19_629
    ws: int | None = 3
    window: int = 9000  # the field it sends: shifted by ws once both scale
    # Close the window (0) once this many octets have come, until probes
    # of it have come: then open it again.
    close_at: int | None = None
    probes_wanted: int = 1
    synack: Segment | None = None
    isn: int = 0  # ipd's first sequence number
    rcv: int = 0  # relative to it: the next octet expected
    acked: int = 0  # the most the peer has acknowledged
    data: bytearray = field(default_factory=bytearray)
    segments: list[Segment] = field(default_factory=list)  # with data, in order
    windows: list[int] = field(default_factory=list)  # the field of each after SYN
    flight: int = 0  # the most octets out past what the peer acknowledged
    probes: list[Segment] = field(default_factory=list)
    closed: bool = False  # its window is 0 for now
    fin: bool = False
    nxt: int = ISS + 1  # the peer's next sequence number, after its SYN

    def shift(self) -> int:
        """What the peer's window field counts in: scaled only when both
        SYNs said so (RFC 7323), and never by more than 14."""
        both = self.ws is not None and self.synack and self.synack.ws is not None
        return min(self.ws, 14) if both else 0

    def allowed(self) -> int:
        return 0 if self.closed else self.window << self.shift()

    def quiet(self) -> float:
        """How long the wire stays quiet before the peer takes a burst as
        done: QUIET once the window has no room for another segment, else
        SLACK, so that a pause in the sender is not taken for its end."""
        room = self.allowed() - (self.rcv - self.acked)
        return QUIET if room < (self.mss or 536) else SLACK

    def send(self, flags: int, seq: int, opts: bytes = b"", data: bytes = b"") -> None:
        ack = (self.isn + self.rcv) % MOD if flags & F_ACK else 0
        window = 0 if self.closed else self.window
        if flags & F_SYN:
            window = min(self.window, 65_535)  # a SYN's window is never scaled
        # Refused: the machine has not opened its end yet.
        with contextlib.suppress(ConnectionRefusedError):
            self.wire.send(
                frame_of(self.port, seq % MOD, ack, flags, window, opts, data)
            )
        if flags & F_ACK:
            self.acked = max(self.acked, self.rcv)

    def next(self, timeout: float) -> Segment | None:
        """The next segment for the peer, or None after timeout seconds."""
        end = time.monotonic() + timeout
        while (left := end - time.monotonic()) > 0:
            self.wire.settimeout(left)
            try:
                frame = self.wire.recv(DATAGRAM)
            except TimeoutError:
                return None
            except ConnectionRefusedError:
                continue  # an earlier send found nobody there yet
            got = segment_of(frame, self.port)
            if got is not None:
                seq, seg = got
                seg.seq = (seq - self.isn) % MOD
                return seg
        return None

    def open(self) -> Segment:
        """Send the SYN, again until the SYN+ACK comes (before the
        machine listens it is reset), and acknowledge it."""
        end = time.monotonic() + LIMIT / 2
        while time.monotonic() < end:
            self.send(F_SYN, ISS, options(self.mss, self.ws))
            seg = self.next(0.2)
            while seg is not None and not seg.flags & F_SYN:
                seg = self.next(0.2)  # a reset: nobody listens yet
            if seg is None:
                continue
            assert seg.flags & F_ACK and seg.ack == ISS + 1, seg
            # Sequence numbers from here are relative to ipd's SYN.
            self.isn = (seg.seq + self.isn) % MOD
            seg.seq = 0
            self.synack, self.rcv = seg, 1
            self.send(F_ACK, ISS + 1)
            return seg
        raise AssertionError("no SYN+ACK")

    def ask(self, data: bytes) -> None:
        """Send data, one segment of it, once: a request."""
        self.send(F_PSH | F_ACK, self.nxt, data=data)
        self.nxt += len(data)

    def take(self) -> bytes:
        """Take what comes, in order, to the FIN, acknowledging each burst
        once it has all come; then close the peer's end."""
        end = time.monotonic() + LIMIT
        owed = False  # something came that is not yet acknowledged
        while not self.fin:
            assert time.monotonic() < end, "the transfer did not finish"
            seg = self.next(self.quiet() if owed else 1.0)
            if seg is None:
                if owed:
                    self.burst_done()
                    owed = False
            elif self.arrive(seg):
                owed = True
        self.send(F_FIN | F_ACK, self.nxt)
        # Its ACK of our FIN, or a FIN again if our ACK was lost.
        for _ in range(20):
            seg = self.next(0.2)
            if seg is not None and seg.ack == self.nxt + 1 and not seg.flags & F_FIN:
                break
            self.send(F_FIN | F_ACK, self.nxt)
        return bytes(self.data)

    def arrive(self, seg: Segment) -> bool:
        """Segment seg has come: whether it brought what the peer takes,
        which it acknowledges with the rest of its burst. What it does not
        take it answers at once, saying what it has."""
        if seg.flags & F_SYN:
            self.send(F_ACK, self.nxt)  # our ACK of it was lost
            return False
        self.windows.append(seg.window)
        if not seg.data and not seg.flags & F_FIN:
            return False
        if self.closed:
            # A closed window takes nothing: a probe is answered with the
            # window still closed, until enough have come.
            if len(seg.data) == 1 and seg.seq == self.rcv:
                self.probes.append(seg)
            self.closed = len(self.probes) < self.probes_wanted
            self.send(F_ACK, self.nxt)
            return False
        self.flight = max(self.flight, seg.end - self.acked)
        assert seg.end - self.acked <= self.allowed(), (seg, self.acked)
        if seg.seq != self.rcv:
            self.send(F_ACK, self.nxt)  # again, or out of order
            return False
        self.segments.append(seg)
        self.data += seg.data
        self.rcv += len(seg.data)
        if seg.flags & F_FIN:
            self.rcv += 1
            self.fin = True
        return True

    def burst_done(self) -> None:
        """All of a burst has come: acknowledge it, closing the window if
        enough has come."""
        if self.close_at is not None and len(self.data) >= self.close_at:
            self.close_at = None
            self.closed = True
        self.send(F_ACK, self.nxt)


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def run_with_peer(
    image: kernel.Image,
    ram_pages: int,
    talk: Callable[[socket.socket], None],
    disk: tuple[Path, int] | None = None,
    typed: str = "",
    options: tuple[str, ...] = (),
):
    """Run image live with its network device's link a UDP socket of the
    test's, and call talk with that socket while it runs: the Run, once
    the machine has stopped. disk is as run_image's, typed what the
    console has to read, then its end, and options any other options of
    `detrytus run`."""
    binary = os.environ.get("DETRYTUS") or shutil.which("detrytus")
    assert binary, "no detrytus command"
    wire = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    # Room for frames of a page: macOS sends no datagram longer than the
    # send buffer, 9,216 octets by default.
    for name in (socket.SO_SNDBUF, socket.SO_RCVBUF):
        wire.setsockopt(socket.SOL_SOCKET, name, 8 * fs.L["PAGE"])
    wire.bind(("127.0.0.1", 0))
    machine = free_port()
    wire.connect(("127.0.0.1", machine))
    args = [
        *("run", "--stats", "--live", "--ram-pages", str(ram_pages)),
        *("--max-steps", "2000000000", "--harts", str(kernel.HARTS)),
        *("--net", f"udp:{machine},127.0.0.1:{wire.getsockname()[1]}"),
        *kernel.disk_options(disk),
        *options,
        str(image.path),
    ]
    proc = subprocess.Popen(
        [binary, *args],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        cwd=kernel.ROOT,
    )
    try:
        proc.stdin.write(typed)
        proc.stdin.close()
        proc.stdin = None  # communicate would flush it
        talk(wire)
        out, err = proc.communicate(timeout=LIMIT)
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.communicate()
        wire.close()
    m = re.search(r"detrytus: (\d+) steps, exit (-?\d+)", err)
    assert m, err
    return kernel.Run(
        out,
        int(m.group(2)),
        image,
        ram_pages,
        kernel.HARTS,
        int(m.group(1)),
        [],
        [],
        [],
    )
