"""Malformed and edge-case frames from the wire leave the IP server alive
and answering (#222, PR 3; Granny's review probe). A panic in ipd ends
networking for every process, so each length and offset a frame gives is
pushed to its edge: TCP options cut short or past the header, data
offsets past the segment, IP header lengths and totals below or past
what the frame holds, UDP lengths around the datagram's, a short ICMP
message, a frame of the Ethernet header alone, a short ARP message, and
a segment of a frame's whole length for no connection.

Afterwards an ICMP echo and the UDP echo service still answer, byte for
byte, and the program's receive still gets the peer's last datagram.
The link drops a frame now and then under a burst, so the battery is
paced, and each echo is asked again, a bounded number of times, until
it answers: a lost frame cannot fail the test, a dead ipd does."""

import time

from tests import tcp_peer
from tests.kernel import build, build_ram_pages, exit_with
from tests.test_ip import ip_call
from tests.test_ipd_wire import (
    F_ACK,
    F_PSH,
    F_RST,
    F_SYN,
    MAC,
    MOD,
    OURS,
    PEER,
    PEER_MAC,
    Wire,
    checksum,
    ether,
    ipv4,
    pseudo,
    udp,
)

UDP_PORT = 5000
PEER_PORT = 1000
UP = b"up"
PACE = 0.05  # seconds between the battery's frames
TRIES = 5  # times each echo is asked before the server counts as gone
ANSWER = 5  # seconds each ask waits for its answer


def program() -> str:
    """Init: bind UDP_PORT, say UP to the peer (again until ARP has
    answered), and exit with the length of the next datagram."""
    datagram = [*PEER.to_bytes(4), *PEER_PORT.to_bytes(2), *UP]
    trytes = ", ".join(map(str, datagram))
    return f"""
        .gp   USER_GP
        {ip_call("IP_BIND", UDP_PORT)}
1:      {ip_call("IP_SEND", "up", len(datagram))}
        bnez  a0, 1b                   # E_TIMEDOUT while ARP is unanswered
        {ip_call("IP_RECEIVE", "rbuf", 1600, 0)}
        mv    s2, a0
        {exit_with("s2")}
up:     .tryte {trytes}
rbuf:   .zero 1600
"""


def raw_tcp(dport, seq, ack, flags, *, hl_words=5, opts=b"", data=b"", n=None):
    """A TCP segment with any data offset, and the options and data given;
    its checksum right for the octets sent (the first n, if given)."""
    seg = bytearray(PEER_PORT.to_bytes(2) + dport.to_bytes(2))
    seg += (seq % MOD).to_bytes(4) + (ack % MOD).to_bytes(4)
    seg += bytes([hl_words << 4, flags]) + (4096).to_bytes(2) + bytes(4)
    seg += opts + data
    if n is not None:
        seg = seg[:n]
    seg[16:18] = checksum(pseudo(PEER, OURS, 6, len(seg)) + bytes(seg)).to_bytes(2)
    return ipv4(6, bytes(seg))


def raw_udp(dport: int, length: int, data: bytes) -> bytes:
    """A UDP datagram whose length field says `length`, with no checksum."""
    seg = PEER_PORT.to_bytes(2) + dport.to_bytes(2) + length.to_bytes(2) + bytes(2)
    return ipv4(17, seg + data)


def ip_with(ihl_words: int, total: int, proto: int, payload: bytes) -> bytes:
    """An IPv4 packet with any header length and total length field."""
    head = bytearray([0x40 | ihl_words, 0, *total.to_bytes(2), 0, 0, 0, 0, 64])
    head += bytes([proto, 0, 0]) + PEER.to_bytes(4) + OURS.to_bytes(4)
    head += bytes(ihl_words * 4 - 20)
    head[10:12] = checksum(bytes(head)).to_bytes(2)
    return bytes(head) + payload


def battery() -> list[bytes]:
    def ip(packet: bytes) -> bytes:
        return ether(MAC, 0x0800, packet)

    frames = []
    # SYNs to the echo service with a header of 24 octets and three data
    # octets past it, whose options are: a length of 0; a length of 1; an
    # MSS of 0; a length that runs past the header; a window shift of
    # 255; no-operations up to an MSS kind as the header's last octet,
    # its length read from the data; an MSS of 1.
    options = (
        bytes([2, 0, 0, 0]),
        bytes([5, 1, 0, 0]),
        bytes([2, 4, 0, 0]),
        bytes([2, 40, 1, 1]),
        bytes([3, 3, 255, 0]),
        bytes([1, 1, 1, 2]),
        bytes([2, 4, 0, 1]),
    )
    for i, opts in enumerate(options):
        syn = raw_tcp(
            7, 1000 * i, 0, F_SYN, hl_words=6, opts=opts, data=b"\x04\xff\xff"
        )
        frames.append(ip(syn))
    # A data offset of 15 words in a segment of 20 octets, and of 15 in
    # one of 60 that holds only no-operations.
    frames.append(ip(raw_tcp(7, 9, 0, F_SYN, hl_words=15, n=20)))
    frames.append(ip(raw_tcp(7, 10, 0, F_SYN, hl_words=15, opts=bytes([1] * 40))))
    # IP: a header of 15 words and a total of just that; a total below the
    # header; a total of 0xffff, past the frame.
    frames.append(ip(ip_with(15, 60, 1, b"")))
    frames.append(ip(ip_with(5, 10, 1, bytes(8))))
    frames.append(ip(ip_with(5, 0xFFFF, 1, bytes(8))))
    # UDP lengths of 0, 7, 9 (past the 8 octets sent) and 0xffff.
    for length in (0, 7, 9, 0xFFFF):
        frames.append(ip(raw_udp(7, length, b"")))
    # An ICMP message of 7 octets; a frame of the Ethernet header alone;
    # an ARP message cut short.
    frames.append(ip(ipv4(1, bytes([8, 0, 0xF7, 0xFF, 0, 0, 0]))))
    frames.append(MAC + PEER_MAC + b"\x08\x00")
    frames.append(ether(MAC, 0x0806, bytes([0, 1, 8, 0, 6, 4, 0, 1])))
    # A segment of a frame's whole length to the echo service, with no
    # connection: refused with a reset.
    frames.append(ip(raw_tcp(7, 5, 6, F_PSH | F_ACK, data=bytes(19683 - 54))))
    return frames


def ask(wire: Wire, frame: bytes, answers) -> bytes:
    """Send `frame` until a frame `answers` picks comes back, TRIES times
    at most."""
    for _ in range(TRIES):
        wire.send(frame)
        try:
            return wire.until(answers, ANSWER)
        except AssertionError:
            continue
    raise AssertionError(f"no answer after {TRIES} tries: the server has gone")


def is_ip(frame: bytes, proto: int) -> bool:
    return frame[12:14] == b"\x08\x00" and frame[23] == proto


def test_ipd_survives_hostile_frames():
    image = build(program(), ip=True)
    got: dict[str, bytes] = {}

    def talk(sock):
        wire = Wire(sock)
        wire.until(lambda f: is_ip(f, 17))  # UP, after ARP
        for frame in battery():
            wire.send(frame)
            time.sleep(PACE)
        echo = bytearray([8, 0, 0, 0, 0x12, 0x34, 0, 1, *range(32)])
        echo[2:4] = checksum(bytes(echo)).to_bytes(2)
        request = ether(MAC, 0x0800, ipv4(1, bytes(echo)))
        got["icmp"] = ask(wire, request, lambda f: is_ip(f, 1) and f[34] == 0)
        still = ether(MAC, 0x0800, udp(PEER_PORT, 7, b"still here"))
        got["udp"] = ask(
            wire, still, lambda f: is_ip(f, 17) and f[42:] == b"still here"
        )
        # The battery's first SYN opened an echo connection (sequence 0):
        # reset it, or it sends its SYN+ACK again until it gives up, and
        # the machine runs on for that.
        wire.send(ether(MAC, 0x0800, raw_tcp(7, 1, 0, F_RST)))
        wire.send(ether(MAC, 0x0800, udp(PEER_PORT, UDP_PORT, b"done")))

    result = tcp_peer.run_with_peer(image, build_ram_pages(image, False), talk)
    assert got["icmp"][42:] == bytes(range(32)), got["icmp"].hex()
    # The peer's address and port, then "done".
    assert result.code_of(0) == 6 + len(b"done"), result.console
