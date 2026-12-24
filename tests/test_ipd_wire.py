"""What the IP server puts on the wire for a fixed script (#222, PR 3):
every frame it sends to tests/tcp_peer.py's peer through an ARP
exchange both ways, a UDP send of the machine's program, an ICMP echo,
the UDP echo service, a TCP connection the peer makes to the program's
listener that carries data both ways and closes, the program's ping of
the peer, a connection the program makes to the peer, and a reset for a
segment no connection takes, held to a committed expectation,
tests/ipd_wire.txt.

Byte for byte is impossible: a TCP connection's first sequence number
is the clock's low word, so any change in ipd's steps moves every
sequence number, acknowledgment and checksum after it. So the frames
are compared normalised: each connection's sequence numbers relative to
ipd's first on it, acknowledgments relative to the peer's (a reset with
no connection keeps its numbers, which are the peer's), checksums
verified here, each
independently of ipd's own sum, and then zeroed, and the IP identification
checked to count up by one from 0 and then zeroed. The run is live, so a
loaded host may make ipd send a frame again (an ARP request its send
gave up on, a segment past its RTO): a frame alike once normalised to
one before it is left out, as what it repeats is what is held.

TRYLOBITE_WIRE_WRITE=1 writes the expectation from a run instead of
checking it, for a change that means to change the wire."""

import contextlib
import os
import socket
import time
from pathlib import Path

import pytest

from tests import tcp_peer
from tests.kernel import build, build_ram_pages, exit_with
from tests.test_ip import close, io, ip_call

EXPECTED = Path(__file__).with_name("ipd_wire.txt")

OURS, PEER = tcp_peer.OURS, tcp_peer.PEER
MAC, PEER_MAC = tcp_peer.MAC, tcp_peer.PEER_MAC
BROADCAST = b"\xff" * 6
MOD = 1 << 32
ISS = 70_000  # the peer's first sequence number, on the connection it makes
CONNECT_ISS = 90_000  # and on the one the program makes
F_FIN, F_SYN, F_RST, F_PSH, F_ACK = 1, 2, 4, 8, 16
FLAG_NAMES = (("F", F_FIN), ("S", F_SYN), ("R", F_RST), ("P", F_PSH), ("A", F_ACK))
WAIT = 30  # seconds the peer waits for any one frame

UDP_PORT = 5000  # the program's UDP port
TCP_PORT = 9000  # and the one it listens on
PEER_PORT = 1000
CONNECT_PORT = 2000  # the peer's port the program connects to
NOBODY = 9001  # a port nothing listens on
# The peer's first sequence number on each connection, by the peer's port.
PEER_ISS = {PEER_PORT: ISS, CONNECT_PORT: CONNECT_ISS}
PING_TICKS = 10_000_000  # how long the program's ping waits for its reply
LISTENING = b"listening"
HELLO = b"hello"
WORLD = b"world!"


def program() -> str:
    """Init: bind UDP_PORT, listen on TCP_PORT, tell the peer so in a
    datagram (sent again until ARP has answered), take a connection,
    read what comes, write WORLD, close; once the peer's datagram says
    go, ping the peer and connect to its CONNECT_PORT; then wait for the
    peer's last datagram, and exit with what the read took."""
    datagram = [*PEER.to_bytes(4), *PEER_PORT.to_bytes(2), *LISTENING]
    trytes = ", ".join(map(str, datagram))
    return f"""
        .gp   USER_GP
        {ip_call("IP_BIND", UDP_PORT)}
        {ip_call("IP_LISTEN", TCP_PORT, 0)}
1:      {ip_call("IP_SEND", "listening", len(datagram))}
        bnez  a0, 1b                   # E_TIMEDOUT while ARP is unanswered
        {ip_call("IP_ACCEPT")}
        mv    s1, a0
        {io("SYS_READ", "s1", "rbuf", 1600)}
        mv    s2, a0
        {io("SYS_WRITE", "s1", "world", len(WORLD))}
        {close("s1")}
        {ip_call("IP_RECEIVE", "rbuf", 1600, 0)}
        {ip_call("IP_PING", PEER, 1, PING_TICKS)}
        {ip_call("IP_CONNECT", PEER, CONNECT_PORT)}
        {ip_call("IP_RECEIVE", "rbuf", 1600, 0)}
        {exit_with("s2")}
listening: .tryte {trytes}
world:  .ascii "{WORLD.decode()}"
rbuf:   .zero 1600
"""


def checksum(octets: bytes) -> int:
    return tcp_peer.checksum(octets)


def pseudo(src: int, dst: int, proto: int, n: int) -> bytes:
    return src.to_bytes(4) + dst.to_bytes(4) + bytes([0, proto]) + n.to_bytes(2)


def ipv4(proto: int, payload: bytes) -> bytes:
    """An IPv4 packet from the peer to us, with its header's checksum."""
    head = bytearray([0x45, 0, *(20 + len(payload)).to_bytes(2), 0, 0, 0, 0, 64])
    head += bytes([proto, 0, 0]) + PEER.to_bytes(4) + OURS.to_bytes(4)
    head[10:12] = checksum(bytes(head)).to_bytes(2)
    return bytes(head) + payload


def ether(dst: bytes, kind: int, payload: bytes) -> bytes:
    return dst + PEER_MAC + kind.to_bytes(2) + payload


def arp(op: int, tha: bytes, tpa: int) -> bytes:
    body = bytes([0, 1, 8, 0, 6, 4, 0, op]) + PEER_MAC + PEER.to_bytes(4)
    return body + tha + tpa.to_bytes(4)


def udp(sport: int, dport: int, data: bytes) -> bytes:
    n = 8 + len(data)
    seg = bytearray(sport.to_bytes(2) + dport.to_bytes(2) + n.to_bytes(2) + bytes(2))
    seg += data
    seg[6:8] = (checksum(pseudo(PEER, OURS, 17, n) + seg) or 0xFFFF).to_bytes(2)
    return ipv4(17, bytes(seg))


def tcp(
    seq: int,
    ack: int,
    flags: int,
    data: bytes = b"",
    opts: bytes = b"",
    sport: int = PEER_PORT,
    dport: int = TCP_PORT,
) -> bytes:
    hl = 20 + len(opts)
    seg = bytearray(sport.to_bytes(2) + dport.to_bytes(2))
    seg += (seq % MOD).to_bytes(4) + (ack % MOD).to_bytes(4)
    seg += bytes([hl // 4 << 4, flags]) + (9000).to_bytes(2) + bytes(4) + opts + data
    seg[16:18] = checksum(pseudo(PEER, OURS, 6, len(seg)) + seg).to_bytes(2)
    return ipv4(6, bytes(seg))


class Wire:
    """The peer's side of the link: what it sends, and every frame the
    machine sends, in order, as it came."""

    def __init__(self, sock: socket.socket):
        self.sock = sock
        self.seen: list[bytes] = []

    def send(self, frame: bytes) -> None:
        # Refused: the machine has not opened its end yet.
        with contextlib.suppress(ConnectionRefusedError):
            self.sock.send(frame)

    def until(self, wanted, seconds: float = WAIT) -> bytes:
        """Frames until one that `wanted` picks, which it returns; an ARP
        request for the peer is answered on the way, whenever it comes."""
        end = time.monotonic() + seconds
        while (left := end - time.monotonic()) > 0:
            self.sock.settimeout(left)
            try:
                frame = self.sock.recv(tcp_peer.DATAGRAM)
            except ConnectionRefusedError:
                continue
            except TimeoutError:
                break
            self.seen.append(frame)
            asks = frame[12:14] == b"\x08\x06" and frame[20:22] == b"\x00\x01"
            if asks and frame[38:42] == PEER.to_bytes(4):
                self.send(ether(MAC, 0x0806, arp(2, MAC, OURS)))
            if wanted(frame):
                return frame
        raise AssertionError(f"no frame came that was wanted, after {len(self.seen)}")


def is_tcp(frame: bytes, flags: int | None = None) -> bool:
    if frame[12:14] != b"\x08\x00" or frame[23] != 6:
        return False
    at = 14 + (frame[14] & 15) * 4
    return flags is None or frame[at + 13] == flags


def tcp_field(frame: bytes, at: int, n: int) -> int:
    start = 14 + (frame[14] & 15) * 4 + at
    return int.from_bytes(frame[start : start + n])


def is_icmp(frame: bytes, kind: int) -> bool:
    return frame[12:14] == b"\x08\x00" and frame[23] == 1 and frame[34] == kind


def script(wire: Wire) -> None:
    """The peer's part, each step once the machine has answered the last."""
    # The program's datagram: its ARP request first, answered by `until`.
    wire.until(lambda f: f[12:14] == b"\x08\x00" and f[23] == 17)
    # An echo request: 32 octets after its header.
    echo = bytearray([8, 0, 0, 0, 0x12, 0x34, 0, 1, *range(32)])
    echo[2:4] = checksum(bytes(echo)).to_bytes(2)
    wire.send(ether(MAC, 0x0800, ipv4(1, bytes(echo))))
    wire.until(lambda f: f[12:14] == b"\x08\x00" and f[23] == 1)
    # A datagram to the echo service.
    wire.send(ether(MAC, 0x0800, udp(PEER_PORT, 7, b"echo me")))
    wire.until(lambda f: f[12:14] == b"\x08\x00" and f[23] == 17)
    # Who has 10.0.0.2?
    wire.send(ether(BROADCAST, 0x0806, arp(1, bytes(6), OURS)))
    wire.until(lambda f: f[12:14] == b"\x08\x06" and f[20:22] == b"\x00\x02")
    # TCP: SYN with an MSS and a window scale, then the handshake's ACK.
    opts = bytes([2, 4, *(1460).to_bytes(2), 1, 3, 3, 3])
    wire.send(ether(MAC, 0x0800, tcp(ISS, 0, F_SYN, opts=opts)))
    synack = wire.until(lambda f: is_tcp(f, F_SYN | F_ACK))
    isn = tcp_field(synack, 4, 4)
    rcv = isn + 1
    wire.send(ether(MAC, 0x0800, tcp(ISS + 1, rcv, F_ACK)))
    # Data to the program, and what it writes back: acknowledged when it
    # comes, until the machine's FIN.
    wire.send(ether(MAC, 0x0800, tcp(ISS + 1, rcv, F_PSH | F_ACK, HELLO)))
    sent = ISS + 1 + len(HELLO)
    while True:
        f = wire.until(lambda f, rcv=rcv: is_tcp(f) and tcp_field(f, 4, 4) == rcv % MOD)
        at = 14 + (f[14] & 15) * 4
        total = int.from_bytes(f[16:18])
        data = f[at + (f[at + 12] >> 4) * 4 : 14 + total]
        rcv += len(data) + (f[at + 13] & F_FIN)
        if data or f[at + 13] & F_FIN:
            wire.send(ether(MAC, 0x0800, tcp(sent, rcv, F_ACK)))
        if f[at + 13] & F_FIN:
            break
    # Ours, and its acknowledgment.
    wire.send(ether(MAC, 0x0800, tcp(sent, rcv, F_FIN | F_ACK)))
    wire.until(lambda f: is_tcp(f, F_ACK) and tcp_field(f, 8, 4) == (sent + 1) % MOD)
    # Go on: the program pings the peer, which answers.
    wire.send(ether(MAC, 0x0800, udp(PEER_PORT, UDP_PORT, b"go")))
    request = wire.until(lambda f: is_icmp(f, 8))
    total = int.from_bytes(request[16:18])
    reply = bytearray(request[34 : 14 + total])
    reply[0] = 0
    reply[2:4] = bytes(2)
    reply[2:4] = checksum(bytes(reply)).to_bytes(2)
    wire.send(ether(MAC, 0x0800, ipv4(1, bytes(reply))))
    # Then it connects: its SYN, the peer's SYN+ACK with an MSS and a
    # window scale, and its ACK.
    syn = wire.until(lambda f: is_tcp(f, F_SYN) and tcp_field(f, 2, 2) == CONNECT_PORT)
    port, isn = tcp_field(syn, 0, 2), tcp_field(syn, 4, 4)
    out = {"sport": CONNECT_PORT, "dport": port}
    synack = tcp(CONNECT_ISS, isn + 1, F_SYN | F_ACK, opts=opts, **out)
    wire.send(ether(MAC, 0x0800, synack))
    wire.until(lambda f: is_tcp(f, F_ACK) and tcp_field(f, 2, 2) == CONNECT_PORT)
    # A segment for no connection: refused with a reset.
    stray = tcp(123_456, 654_321, F_PSH | F_ACK, b"stray", dport=NOBODY)
    wire.send(ether(MAC, 0x0800, stray))
    wire.until(lambda f: is_tcp(f, F_RST))
    # The peer resets the program's connection, which ipd answers with
    # nothing: closed at the program's exit, it would send its FIN again
    # until it gave up, and the machine would run on for that.
    reset = tcp(CONNECT_ISS + 1, 0, F_RST, **out)
    wire.send(ether(MAC, 0x0800, reset))
    # The program's last receive: it exits.
    wire.send(ether(MAC, 0x0800, udp(PEER_PORT, UDP_PORT, b"done")))


def normalised(frames: list[bytes]) -> list[tuple[str, str]]:
    """Each frame as (what it is, its octets in hex), normalised as the
    module says, each checksum verified first; a frame alike to one
    before it left out."""
    out: list[tuple[str, str]] = []
    ident = 0
    isns: dict[tuple[int, int], int] = {}  # ipd's first, by the two ports
    for raw in frames:
        f = bytearray(raw)
        assert f[6:12] == MAC, raw.hex()
        kind = int.from_bytes(f[12:14])
        if kind == 0x0806:
            op = int.from_bytes(f[20:22])
            what = f"arp {'request' if op == 1 else 'reply'} for {f[38:42].hex()}"
        else:
            assert kind == 0x0800, raw.hex()
            ihl = (f[14] & 15) * 4
            total = int.from_bytes(f[16:18])
            assert len(f) == 14 + total, raw.hex()
            assert checksum(bytes(f[14 : 14 + ihl])) == 0, f"IP checksum: {raw.hex()}"
            # Every packet ipd sends counts the identification on by one,
            # from 0 at its start: so a frame sent again has its own.
            assert int.from_bytes(f[18:20]) == ident, (ident, raw.hex())
            ident += 1
            f[18:20] = f[24:26] = bytes(2)
            src, dst = int.from_bytes(f[26:30]), int.from_bytes(f[30:34])
            at, proto, n = 14 + ihl, f[23], total - ihl
            body = bytes(f[at : at + n])
            if proto == 1:
                assert checksum(body) == 0, f"ICMP checksum: {raw.hex()}"
                f[at + 2 : at + 4] = bytes(2)
                what = f"icmp type {f[at]}"
            elif proto == 17:
                assert body[6:8] != bytes(2), "ipd always sends a UDP checksum"
                sum_ = checksum(pseudo(src, dst, 17, n) + body)
                assert sum_ == 0, f"UDP checksum: {raw.hex()}"
                f[at + 6 : at + 8] = bytes(2)
                what = f"udp {int.from_bytes(body[0:2])}>{int.from_bytes(body[2:4])}"
            else:
                assert proto == 6, raw.hex()
                sum_ = checksum(pseudo(src, dst, 6, n) + body)
                assert sum_ == 0, f"TCP checksum: {raw.hex()}"
                seq, ack = int.from_bytes(body[4:8]), int.from_bytes(body[8:12])
                flags = body[13]
                ports = (int.from_bytes(body[0:2]), int.from_bytes(body[2:4]))
                if ports not in isns and flags & F_SYN:
                    isns[ports] = seq
                if ports in isns:
                    rseq = (seq - isns[ports]) % MOD
                    rack = (ack - PEER_ISS[ports[1]]) % MOD if flags & F_ACK else ack
                else:
                    # A reset for no connection: its numbers are the peer's.
                    rseq, rack = seq, ack
                f[at + 4 : at + 8] = rseq.to_bytes(4)
                f[at + 8 : at + 12] = rack.to_bytes(4)
                f[at + 16 : at + 18] = bytes(2)
                names = "".join(c for c, b in FLAG_NAMES if flags & b)
                what = (
                    f"tcp {names} seq {rseq} ack {rack} "
                    f"window {int.from_bytes(body[14:16])} "
                    f"data {len(body) - (body[12] >> 4) * 4}"
                )
        line = (what, bytes(f).hex())
        if line not in out:
            out.append(line)
    return out


def read_expected() -> list[tuple[str, str]]:
    lines = EXPECTED.read_text().splitlines()
    return [(lines[i][2:], lines[i + 1]) for i in range(0, len(lines), 2)]


def test_ipd_puts_the_expected_frames_on_the_wire():
    image = build(program(), ip=True)
    seen: list[bytes] = []

    def talk(sock):
        wire = Wire(sock)
        try:
            script(wire)
        finally:
            seen.extend(wire.seen)

    result = tcp_peer.run_with_peer(image, build_ram_pages(image, False), talk)
    assert result.code_of(0) == len(HELLO), result.console
    got = normalised(seen)
    if os.environ.get("TRYLOBITE_WIRE_WRITE"):
        EXPECTED.write_text("".join(f"# {w}\n{h}\n" for w, h in got))
    want = read_expected()
    assert [w for w, _ in got] == [w for w, _ in want]
    assert got == want


def as_ours(packet: bytes) -> bytes:
    """A packet the peer would send, as a frame from our interface, for
    normalised to take."""
    return PEER_MAC + MAC + b"\x08\x00" + packet


@pytest.mark.parametrize(
    "packet, at, name",
    [
        (tcp(ISS, 0, F_SYN), 20 + 16, "TCP"),
        (udp(PEER_PORT, 7, b"x"), 20 + 6, "UDP"),
        (ipv4(1, bytes([0, 0, 0xFF, 0xFF, 0, 0, 0, 0])), 20 + 2, "ICMP"),
        (tcp(ISS, 0, F_SYN), 10, "IP"),
    ],
    ids=["TCP", "UDP", "ICMP", "IP"],
)
def test_normalised_verifies_each_checksum(packet, at, name):
    # Sound, the frame passes; with one bit of its checksum wrong it fails
    # on that checksum, so a normalised comparison cannot pass over a
    # damaged frame.
    normalised([as_ours(packet)])
    damaged = bytearray(packet)
    damaged[at] ^= 1
    with pytest.raises(AssertionError, match=f"^{name} checksum"):
        normalised([as_ours(bytes(damaged))])
