"""The IP server (servers/ipd/ipd.s, servers/ipd): ARP, ICMP echo, UDP and
TCP over IPv4, above the network server. On a loopback link every frame
it sends comes back to it, so pinging its own address runs the whole
exchange: an ARP request and its reply, an echo request and its reply,
each sent and taken in."""

import contextlib
import re
import time

import pytest

from tests import tcp_peer
from tests.kernel import (
    EXIT,
    OPEN_NET,
    ROOT,
    assemble_file,
    bin_disk,
    build,
    build_ram_pages,
    exit_with,
    run_image,
    wait_for,
)
from tests.kernel import run as run_kernel
from tests.test_descriptors import JOIN, stack, sys, thread
from tests.test_files import L, report, said
from tests.test_pipes import GO, NOWHERE, PAGE_END, PINFO, go, spawn

OURS = (10 << 24) + 2  # 10.0.0.2, the server's address until told otherwise
WAIT = 100_000  # rounds a ping may take: each frame waits up to 1,000 for the link


def run(*args, link="loop", **kwargs):
    """A run with the network and IP servers, processes 1 and 2."""
    return run_kernel(*args, ip=True, link=link, **kwargs)


def ip_call(op: str, *words: int | str) -> str:
    def load(w: int | str) -> str:
        # A label's address, or a number or constant (in capitals) itself.
        return "la" if str(w).isidentifier() and not str(w).isupper() else "li"

    regs = "".join(f"\n        {load(w)}    a{3 + i}, {w}" for i, w in enumerate(words))
    return f"""
        CALL_IP
        li    a2, {op}{regs}
        sys"""


def ping(address: int, seq: int = 1, wait: int = WAIT) -> str:
    """A ping; a0 is 1 for a reply (the rounds it took vary), else the error."""
    return (
        ip_call("IP_PING", address, seq, wait)
        + """
        blez  a0, 1f
        li    a0, 1
1:"""
    )


def until(pid: str, state: str) -> str:
    """Wait until process pid's PI_STATE is state (data=PINFO): ST_RECV
    for one waiting for init's go, ST_REPLY for one whose call the IP
    server holds."""
    return f"""
7:      li    a0, SYS_YIELD
        sys
        li    a0, SYS_PROC
        mv    a1, {pid}
        la    a2, pinfo
        sys
        lw    t0, pinfo + PI_STATE
        li    t1, {state}
        bne   t0, t1, 7b"""


# A lookup of "ip", waiting for it to register: its protocol, or the error.
LOOKUP_IP = """
        li    a0, SYS_LOOKUP
        la    a1, ipname
        li    a2, LOOKUP_WAIT
        sys
        bltz  a0, 1f
        mv    a0, a1
1:"""


def test_it_registers_and_refuses_a_call_it_does_not_know():
    result = run(
        report(
            LOOKUP_IP,
            ip_call("IP_ADDRESS"),
            ip_call("99"),  # no such operation
            data='ipname: .string "ip"',
        )
    )
    assert said(result) == [L["IP_PROTOCOL"], 0, L["E_INVAL"]], result.console
    assert result.exit_code == 0


def test_a_ping_to_its_own_address_comes_back():
    result = run(report(ping(OURS), ping(OURS, 2)))
    assert said(result) == [1, 1], result.console
    # Nobody waits once init is done, though the server listens: it stops.
    assert result.exit_code == 0


def test_address_says_the_defaults_and_config_changes_them():
    other = (192 << 24) + (168 << 16) + 7
    result = run(
        report(
            ip_call("IP_ADDRESS") + "\n        mv a0, a1",
            ip_call("IP_ADDRESS") + "\n        mv a0, a2",
            ip_call("IP_ADDRESS") + "\n        mv a0, a3",
            ip_call("IP_CONFIG", other, 16, 0),
            ip_call("IP_ADDRESS") + "\n        mv a0, a1",
            ping(other),
            ping(OURS),  # not ours any more, and off the network: no way there
            ip_call("IP_CONFIG", 0, 16, 0),
            ip_call("IP_CONFIG", other, 33, 0),
        )
    )
    assert said(result) == [
        OURS,
        24,
        OURS - 1,
        0,
        other,
        1,
        L["E_NOROUTE"],
        L["E_INVAL"],
        L["E_INVAL"],
    ], result.console


def test_a_ping_nobody_answers_runs_out_of_time():
    # 10.0.0.9 is on the network, but nobody answers ARP for it.
    result = run(report(ping(OURS + 7, wait=20_000), ping(OURS)))
    assert said(result) == [L["E_TIMEDOUT"], 1], result.console


def test_a_ping_through_the_gateway_waits_for_the_gateway():
    # 8.8.8.8 is off the network: the request goes to 10.0.0.1, which
    # nobody answers for.
    result = run(report(ping(8 << 24 | 8 << 16 | 8 << 8 | 8, wait=20_000)))
    assert said(result) == [L["E_TIMEDOUT"]], result.console


def test_a_bad_ping_is_refused():
    result = run(
        report(
            ping(0),
            ping(1 << 32),
            ping(OURS, -1),
            ping(OURS, 65536),
            ping(OURS, 1, 0),
        )
    )
    assert said(result) == [L["E_INVAL"]] * 5, result.console


def test_addresses_past_2_to_the_31_come_and_go_whole():
    # A message's words reach the server, and its reply's words the
    # caller, whole: 192.168.1.2 is past an i32, and 2^32 + 5 would be 5
    # if it were cut to 32 bits.
    mine = (192 << 24) + (168 << 16) + (1 << 8) + 2
    result = run(
        report(
            ip_call("IP_CONFIG", mine, 24, mine - 1),
            ip_call("IP_ADDRESS") + "\n        mv a0, a1",
            ip_call("IP_ADDRESS") + "\n        mv a0, a3",
            ip_call("IP_CONFIG", (1 << 32) + 5, 24, 0),
            ip_call("IP_CONFIG", mine, 24, 1 << 32),
            ip_call("IP_ADDRESS") + "\n        mv a0, a1",
        )
    )
    assert said(result) == [0, mine, mine - 1, L["E_INVAL"], L["E_INVAL"], mine], (
        result.console
    )


def checksum(octets: list[int]) -> int:
    """The Internet checksum of the octets, an odd last one padded with 0."""
    padded = octets + [0] * (len(octets) % 2)
    total = sum(padded[i] << 8 | padded[i + 1] for i in range(0, len(padded), 2))
    while total > 0xFFFF:
        total = (total & 0xFFFF) + (total >> 16)
    return ~total & 0xFFFF


def be(value: int, n: int) -> list[int]:
    """value as n big-endian octets."""
    return [value >> 8 * (n - 1 - i) & 255 for i in range(n)]


def be_at(octets: list[int], at: int) -> int:
    """The big-endian number in the two octets at at."""
    return octets[at] << 8 | octets[at + 1]


def ipv4(total: int, proto: int, words: int = 5, dst: int = OURS) -> list[int]:
    """An IPv4 header from 10.0.0.9, words long, with its checksum."""
    header = [0x40 | words, 0, *be(total, 2), 0, 0, 0, 0, 64, proto, 0, 0]
    header += be(OURS + 7, 4) + be(dst, 4) + [0] * (4 * (words - 5))
    header[10:12] = be(checksum(header), 2)
    return header


def frame(label: str, octets: list[int]) -> str:
    """A frame to everyone, of IPv4, from 02:00:00:00:00:09, then octets:
    one per tryte, at label, with label_n its length."""
    octets = [255] * 6 + [2, 0, 0, 0, 0, 9, 8, 0] + octets
    lines = "".join(
        f"\n        .tryte {', '.join(map(str, octets[i : i + 16]))}"
        for i in range(0, len(octets), 16)
    )
    return f"\n        .equ  {label}_n, {len(octets)}\n{label}:{lines}"


def put_frame(label: str) -> str:
    """Send the frame at label to the network server, as the IP server
    sends one: on the loopback link it comes back to the IP server. Program
    0, the network server's parent, opens its descriptor for it first."""
    return f"""
        {OPEN_NET}
        li    a0, SYS_IOCALL
        li    a1, NET_FD
        li    a2, IO_WRITE
        la    a3, {label}
        li    a4, {label}_n
        sys"""


def echo_request(n: int) -> list[int]:
    """An ICMP echo request of n octets, with its checksum."""
    message = [8, 0, 0, 0, 0, 1, 0, 1, *range(n - 8)]
    message[2:4] = be(checksum(message), 2)
    return message


def tcp_syn(offset: int, sport: int = 1000, dport: int = 7) -> list[int]:
    """A TCP SYN from 10.0.0.9 port sport to our port dport, by default 7,
    the echo service, with a data offset of offset words and its
    checksum."""
    segment = [*be(sport, 2), *be(dport, 2), *be(1, 4), *be(0, 4)]
    segment += [offset << 4, 2, *be(4096, 2), 0, 0, 0, 0]
    pseudo = be(OURS + 7, 4) + be(OURS, 4) + [0, 6, *be(len(segment), 2)]
    segment[16:18] = be(checksum(pseudo + segment), 2)
    return segment


def test_malformed_frames_are_dropped():
    # Each frame is dropped as it is taken in, and the server goes on:
    # the ping after them is answered. The loopback link gives frames
    # back in the order they went, so the ping's own come after them.
    result = run(
        report(
            put_frame("short"),
            put_frame("long"),
            put_frame("deep"),
            put_frame("tcp"),
            ping(OURS),
            data=frame("short", [0x45, 0, 0, 20, 0, 0])  # 20 octets in all
            # IP total length 2,000 in a frame of 60 octets.
            + frame("long", ipv4(2000, 1) + echo_request(26))
            # A header of 15 words, longer than the frame and its total.
            + frame("deep", ipv4(26, 1, words=15)[:26])
            # A TCP data offset of 3 words, less than a header.
            + frame("tcp", ipv4(40, 6) + tcp_syn(3)),
        )
    )
    assert said(result) == [0, 0, 0, 0, 1], result.console


def from_peer(packet: list[int]) -> bytes:
    """An IPv4 packet from tests/tcp_peer.py's peer, in a frame to the
    machine's interface."""
    return tcp_peer.MAC + tcp_peer.PEER_MAC + b"\x08\x00" + bytes(packet)


def to_peer(frame: bytes) -> tuple[int, int, int, bytes] | None:
    """A frame the machine sent: its IP protocol, destination port, TCP
    flags (0 otherwise) and UDP data (b"" for TCP); None if it is not
    IPv4."""
    if len(frame) < 42 or frame[12:14] != b"\x08\x00":
        return None
    at = 14 + (frame[14] & 15) * 4
    end = 14 + be_at(list(frame), 16)
    if frame[23] == 6:
        return 6, be_at(list(frame), at + 2), frame[at + 13], b""
    return frame[23], be_at(list(frame), at + 2), 0, frame[at + 8 : end]


def until_answer(wire, answer, seconds: float = 30) -> list[tuple] | None:
    """What the machine sends (to_peer), up to the first that answer
    picks: what came before it; None if none came within seconds."""
    before = []
    end = time.monotonic() + seconds
    while (left := end - time.monotonic()) > 0:
        wire.settimeout(left)
        try:
            got = to_peer(wire.recv(tcp_peer.DATAGRAM))
        except ConnectionRefusedError:
            continue  # a send that found nobody there yet
        except TimeoutError:
            break
        if got is not None and answer(got):
            return before
        before.append(got)
    return None


def peer_send(wire, packet: list[int]) -> None:
    with contextlib.suppress(ConnectionRefusedError):  # not up yet
        wire.send(from_peer(packet))


def test_a_peer_gets_no_answer_to_a_malformed_packet():
    # Each malformed packet is followed by its well-formed twin, which is
    # answered; the machine answers in the order packets come, so an
    # answer to the malformed one would come first. An echo datagram
    # whose IP total length runs past its frame: with no checksum to
    # fail, only the length check drops it. A SYN to the echo service
    # with a data offset of 3 words: only the offset check drops it. The
    # program then takes a connection on port 9000 and ends.
    image = build(
        f"""
        .gp   USER_GP
        {ip_call("IP_LISTEN", 9000, 0)}
        {ip_call("IP_ACCEPT")}
        mv    s1, a0
        {exit_with("s1")}
""",
        ip=True,
    )
    hello = udp(7, b"hello", csum=0)
    good = udp(7, b"good", csum=0)
    past = ipv4(20 + 8 + 4 + 100, 17) + udp(7, b"evil", csum=0)[20:]
    seen = {}

    def talk(wire):
        # The echo service answers once the IP server is up.
        for _ in range(100):
            peer_send(wire, hello)
            if until_answer(wire, lambda g: g[3] == b"hello", 0.3) is not None:
                break
        peer_send(wire, past)
        peer_send(wire, good)
        seen["udp"] = until_answer(wire, lambda g: g[3] == b"good")
        peer_send(wire, ipv4(40, 6) + tcp_syn(3, sport=1001))
        peer_send(wire, ipv4(40, 6) + tcp_syn(5, sport=1002))
        seen["tcp"] = until_answer(wire, lambda g: g[:3] == (6, 1002, 0x12))
        tcp_peer.Peer(wire, 9000).open()

    result = tcp_peer.run_with_peer(image, build_ram_pages(image, False), talk)
    assert result.code_of(0) == 0, result.console
    assert seen["udp"] is not None and seen["tcp"] is not None, seen
    assert [g for g in seen["udp"] if g and g[3] == b"evil"] == [], seen
    assert [g for g in seen["tcp"] if g and g[:2] == (6, 1001)] == [], seen


def test_a_syn_to_port_0_is_refused():
    # Nobody can listen on port 0, so a SYN to it is reset, as to any
    # port nobody listens on: it must not be taken for a process that
    # listens on no port (ipd's ports table holds 0 for those). The
    # program then takes a connection on port 9000 and ends.
    image = build(
        f"""
        .gp   USER_GP
        {ip_call("IP_LISTEN", 9000, 0)}
        {ip_call("IP_ACCEPT")}
        mv    s1, a0
        {exit_with("s1")}
""",
        ip=True,
    )
    hello = udp(7, b"hello", csum=0)
    seen = {}

    def talk(wire):
        # The echo service answers once the IP server is up.
        for _ in range(100):
            peer_send(wire, hello)
            if until_answer(wire, lambda g: g[3] == b"hello", 0.3) is not None:
                break
        peer_send(wire, ipv4(40, 6) + tcp_syn(5, sport=1003, dport=0))
        seen["rst"] = until_answer(wire, lambda g: g[:3] == (6, 1003, 0x14))
        tcp_peer.Peer(wire, 9000).open()

    result = tcp_peer.run_with_peer(image, build_ram_pages(image, False), talk)
    assert result.code_of(0) == 0, result.console
    assert seen["rst"] is not None, seen


def test_with_no_link_a_ping_fails():
    result = run(report(ping(OURS)), link=None)
    assert said(result) == [L["E_IO"]], result.console


def test_ping_in_the_shell_says_each_reply():
    result = run_image(
        assemble_file(ROOT / "shell.s"),
        input="ping 10.0.0.2 2\nping 10.0.0.9 1\nping 10.0.0\nping 10.0.0.2 x\n",
        disk=bin_disk(),
        link="loop",
        max_steps=10_000_000,
    )
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    assert re.fullmatch(
        r"\$ ping 10\.0\.0\.2 2\n"
        r"reply from 10\.0\.0\.2: seq 1, \d+\.\d{3} ms\n"
        r"reply from 10\.0\.0\.2: seq 2, \d+\.\d{3} ms\n"
        r"\$ ping 10\.0\.0\.9 1\n"
        r"no reply from 10\.0\.0\.9: seq 1\n"
        r"sh: exit 1\n"
        r"\$ ping 10\.0\.0\n"
        r"ping: 10\.0\.0: not a host name\n"
        r"sh: exit 1\n"
        r"\$ ping 10\.0\.0\.2 x\n"
        r"usage: ping HOST \[COUNT\]\n"
        r"sh: exit 2\n"
        r"\$ \n",
        out,
    ), out


IFCONFIG_USAGE = (
    r"usage: ifconfig \[ADDRESS/PREFIX \[GATEWAY\]\], "
    r"or ifconfig nameserver ADDRESS\n"
)


def test_ifconfig_says_and_sets_the_address():
    result = run_image(
        assemble_file(ROOT / "shell.s"),
        input="ifconfig\nifconfig 192.168.1.7/16\nifconfig\n"
        "ifconfig 192.168.1.7/16 0.0.0.0\nifconfig\nping 192.168.1.7 1\n"
        "ifconfig 10.0.0.3/33\nifconfig 0.0.0.0/8\n"
        "ifconfig nameserver 0.0.0.0\nifconfig\nifconfig nameserver 9.9.9.9\n"
        "ifconfig\nifconfig nameserver x\n",
        disk=bin_disk(),
        link="loop",
        max_steps=30_000_000,
    )
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    assert re.fullmatch(
        r"\$ ifconfig\ninet 10\.0\.0\.2/24 gateway 10\.0\.0\.1 nameserver 10\.0\.0\.3\n"
        r"\$ ifconfig 192\.168\.1\.7/16\n"
        r"\$ ifconfig\n"
        r"inet 192\.168\.1\.7/16 gateway 10\.0\.0\.1 nameserver 10\.0\.0\.3\n"
        r"\$ ifconfig 192\.168\.1\.7/16 0\.0\.0\.0\n"
        r"\$ ifconfig\ninet 192\.168\.1\.7/16 gateway none nameserver 10\.0\.0\.3\n"
        r"\$ ping 192\.168\.1\.7 1\nreply from 192\.168\.1\.7: seq 1, \d+\.\d{3} ms\n"
        r"\$ ifconfig 10\.0\.0\.3/33\n" + IFCONFIG_USAGE + r"sh: exit 2\n"
        r"\$ ifconfig 0\.0\.0\.0/8\nifconfig: the IP server refused\nsh: exit 1\n"
        r"\$ ifconfig nameserver 0\.0\.0\.0\n"
        r"\$ ifconfig\ninet 192\.168\.1\.7/16 gateway none nameserver none\n"
        r"\$ ifconfig nameserver 9\.9\.9\.9\n"
        r"\$ ifconfig\ninet 192\.168\.1\.7/16 gateway none nameserver 9\.9\.9\.9\n"
        r"\$ ifconfig nameserver x\n" + IFCONFIG_USAGE + r"sh: exit 2\n"
        r"\$ \n",
        out,
    ), out


# --- UDP ---------------------------------------------------------------------


def datagram(label: str, port: int, text: str, address: int = OURS) -> str:
    """A datagram as a client gives one: address, port, then the data."""
    octets = [address >> 24 & 255, address >> 16 & 255, address >> 8 & 255]
    octets += [address & 255, port >> 8, port & 255]
    return f"""
{label}: .tryte {", ".join(map(str, octets))}
        .ascii "{text}"
{label}_end:"""


def send(label: str) -> str:
    return ip_call("IP_SEND", label, f"{label}_end - {label}")


def tryte_at(label: str, offset: int) -> str:
    return f"""
        la    t0, {label}
        lt    a0, {offset}(t0)"""


def word_at(label: str, offset: int, n: int) -> str:
    """The big-endian number in n octets at label + offset."""
    loads = "".join(
        f"""
        li    t2, 256
        mul   a0, a0, t2
        lt    t2, {offset + i}(t0)
        add   a0, a0, t2"""
        for i in range(n)
    )
    return f"""
        la    t0, {label}
        li    a0, 0{loads}"""


RBUF = "rbuf:   .zero 1600"


def test_the_echo_service_sends_a_datagram_back():
    result = run(
        report(
            ip_call("IP_BIND", 0),
            send("hello"),
            ip_call("IP_RECEIVE", "rbuf", 1600, WAIT),
            word_at("rbuf", 0, 4),  # from our own address,
            word_at("rbuf", 4, 2),  # port 7,
            tryte_at("rbuf", 6),  # with what was sent
            tryte_at("rbuf", 10),
            data=datagram("hello", 7, "hello") + "\n" + RBUF,
        )
    )
    assert said(result) == [49152, 0, 11, OURS, 7, ord("h"), ord("o")], result.console


def test_a_datagram_reaches_the_process_on_its_port():
    # Program 1 binds port 9000 and waits for a datagram; init, on port
    # 5000, sends it one, and exits with the sender port the child saw.
    child = (
        ip_call("IP_BIND", 9000)
        + ip_call("IP_RECEIVE", "rbuf", 1600, 0)
        + """
        mv    s1, a0
        li    a0, SYS_PUTS
        la    a1, rbuf + 6
        sys"""
        + word_at("rbuf", 4, 2)
        + f"""
        li    t0, 100
        mul   a1, a0, t0
        add   a1, a1, s1
        li    a0, SYS_EXIT
        sys
        .gp   USER_GP
{RBUF}
"""
    )
    init = f"""
        .gp   USER_GP
        {ip_call("IP_BIND", 5000)}
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s5, a0
        li    s4, 20000                # time for the child to bind and wait
1:      addi  s4, s4, -1
        bnez  s4, 1b
        {send("dgram")}
        mv    s4, a0
        li    a0, SYS_WAIT
        mv    a1, s5
        sys
        mv    a1, s4
        li    a0, SYS_EXIT
        sys
{datagram("dgram", 9000, "ternary")}
"""
    result = run(init, "        .gp   USER_GP\n" + child)
    assert result.code_of(0) == 0, result.console
    assert result.code_of(4) == 5000 * 100 + 6 + 7, result.console
    assert "ternary" in result.console


def test_datagrams_wait_for_receives_oldest_first():
    result = run(
        report(
            ip_call("IP_BIND", 4000),
            send("one"),
            send("two"),
            ip_call("IP_RECEIVE", "rbuf", 1600, WAIT),
            tryte_at("rbuf", 6),
            # Smaller than the longest datagram: refused, taking nothing.
            ip_call("IP_RECEIVE", "rbuf", 7, WAIT),
            ip_call("IP_RECEIVE", "rbuf", "DATAGRAM_MAX + 5", WAIT),
            ip_call("IP_RECEIVE", "rbuf", 1600, WAIT),
            tryte_at("rbuf", 6),
            ip_call("IP_RECEIVE", "rbuf", 1600, 20_000),  # nothing more
            data=datagram("one", 4000, "a") + datagram("two", 4000, "bb") + RBUF,
        )
    )
    assert said(result) == [
        *(4000, 0, 0, 7, ord("a")),
        *(L["E_INVAL"], L["E_INVAL"], 8, ord("b")),
        L["E_TIMEDOUT"],
    ], result.console


def test_a_receive_of_the_least_size_takes_the_longest_datagram():
    # DATAGRAM_MAX octets of data, in the longest frame, and a buffer of
    # just room for them after the address and port.
    data = "x" * L["DATAGRAM_MAX"]
    result = run(
        report(
            ip_call("IP_BIND", 4000),
            send("big"),
            ip_call("IP_RECEIVE", "rbuf", "DATAGRAM_MAX + 6", WAIT),
            tryte_at("rbuf", 6 + L["DATAGRAM_MAX"] - 1),
            data=datagram("big", 4000, data) + RBUF,
        )
    )
    assert said(result) == [4000, 0, 6 + L["DATAGRAM_MAX"], ord("x")], result.console


# A receive whose copy to the caller fails leaves the datagram for the
# next, whether it was kept for a receive to come or came while one
# waited.


def test_a_receive_that_cannot_copy_out_keeps_the_datagram_it_had_kept():
    # The loopback link gives frames back in the order they went, and
    # the server takes them in that order, so once a ping to our own
    # address has come back the datagram sent before it has been kept.
    result = run(
        report(
            ip_call("IP_BIND", 4000),
            send("one"),
            ping(OURS),
            ip_call("IP_RECEIVE", NOWHERE, 1600, WAIT),
            ip_call("IP_RECEIVE", PAGE_END, 1600, WAIT),  # its first tryte
            ip_call("IP_RECEIVE", "rbuf", 1600, WAIT),
            tryte_at("rbuf", 6),
            ip_call("IP_RECEIVE", "rbuf", 1600, 20_000),  # nothing more
            data=datagram("one", 4000, "a") + RBUF,
        )
    )
    assert said(result) == [
        *(4000, 0, 1, L["E_FAULT"], L["E_FAULT"]),
        *(7, ord("a"), L["E_TIMEDOUT"]),
    ], result.console


def test_a_waiting_receive_that_cannot_copy_out_keeps_the_datagram():
    # Program 1 binds port 9000 and, at init's go, waits to receive into
    # an address it does not have; init sends it a datagram. The test
    # depends on init sending only once that receive is held (ST_REPLY),
    # so the datagram comes to a waiting receive rather than being kept;
    # waiting for the child in ST_RECV first rules out its bind as the
    # held call seen. The child exits with its next receive's answer
    # times 1000 plus the first's. PINFO comes before the datagram:
    # proc fills from the tryte before pinfo, and after the datagram
    # that tryte, past its alignment, would be part of it.
    child = (
        ip_call("IP_BIND", 9000)
        + GO
        + ip_call("IP_RECEIVE", NOWHERE, 1600, 0)
        + "\n        mv    s1, a0"
        + ip_call("IP_RECEIVE", "rbuf", 1600, WAIT)
        + f"""
        li    t0, 1000
        mul   a1, a0, t0
        add   a1, a1, s1
        li    a0, SYS_EXIT
        sys
        .gp   USER_GP
{RBUF}
"""
    )
    init = f"""
        .gp   USER_GP
        {ip_call("IP_BIND", 5000)}
        {spawn(1, "s5")}
        {until("s5", "ST_RECV")}
        {go("s5")}
        {until("s5", "ST_REPLY")}
        {send("dgram")}
        {wait_for("s5")}
        li    a1, 0
        {EXIT}
{PINFO}
{datagram("dgram", 9000, "ternary")}
"""
    result = run(init, "        .gp   USER_GP\n" + child)
    assert result.code_of(0) == 0, result.console
    assert result.code_of(4) == (6 + 7) * 1000 + L["E_FAULT"], result.console


def test_udp_calls_refuse_what_cannot_be_done():
    result = run(
        report(
            send("hello"),  # no port yet
            ip_call("IP_RECEIVE", "rbuf", 1600, 0),
            ip_call("IP_BIND", 65536),
            ip_call("IP_BIND", -1),
            ip_call("IP_BIND", 7),
            ip_call("IP_SEND", "hello", 5),  # shorter than an address and port
            ip_call("IP_RECEIVE", "rbuf", 5, 0),
            send("silent"),  # nobody answers ARP for 10.0.0.9
            send("far"),  # off the network, through the gateway: the same
            ip_call("IP_CONFIG", OURS, 24, 0),
            send("far"),  # and now no way there
            data=datagram("hello", 7, "hello")
            + datagram("silent", 7, "x", OURS + 7)
            + datagram("far", 7, "x", 8 << 24)
            + RBUF,
        )
    )
    assert said(result) == [
        L["E_INVAL"],
        L["E_INVAL"],
        L["E_INVAL"],
        L["E_INVAL"],
        7,
        L["E_INVAL"],
        L["E_INVAL"],
        L["E_TIMEDOUT"],
        L["E_TIMEDOUT"],
        0,
        L["E_NOROUTE"],
    ], result.console


def udp(port: int, data: bytes, length: int | None = None, csum: int | None = None):
    """An IPv4 packet to us carrying a UDP datagram from 10.0.0.9 port
    1000 to port, with data; its UDP length and checksum right unless
    length or csum say otherwise (a checksum of 0 says there is none)."""
    n = 8 + len(data)
    segment = [*be(1000, 2), *be(port, 2), *be(n if length is None else length, 2)]
    segment += [0, 0, *data]
    if csum is None:
        pseudo = be(OURS + 7, 4) + be(OURS, 4) + [0, 17, *be(n, 2)]
        csum = checksum(pseudo + segment) or 0xFFFF
    segment[6:8] = be(csum, 2)
    return ipv4(20 + n, 17) + segment


def wrong(csum: int) -> int:
    """A checksum that is not csum, and not 0, which says there is none."""
    return csum ^ 0x100 or 0xFFFF


# What a receive on port 4000 says of the datagram "good" puts there:
# the length (address, port, "ok"), the sender's address and port, and
# the data's first octet; then a receive that finds nothing more.
GOOD = (8, OURS + 7, 1000, ord("o"), L["E_TIMEDOUT"])


def receive_good() -> list[str]:
    return [
        ip_call("IP_RECEIVE", "rbuf", 1600, WAIT),
        word_at("rbuf", 0, 4),
        word_at("rbuf", 4, 2),
        tryte_at("rbuf", 6),
        ip_call("IP_RECEIVE", "rbuf", 1600, 20_000),
    ]


def raw_datagram(label: str, address: list[int], port: int = 9) -> str:
    """A client datagram whose address trytes are as given, octets or not."""
    trytes = [*address, port >> 8, port & 255]
    return f"""
{label}: .tryte {", ".join(map(str, trytes))}
        .ascii "x"
{label}_end:"""


def test_a_send_to_an_address_outside_32_bits_is_refused():
    # The address is its four trytes, each with its sign, as base 256:
    # outside 1 .. 2^32 - 1 it is refused, and inside it is that address
    # even when a tryte is not an octet: 10, 0, 1, -254 is 10.0.0.2.
    result = run(
        report(
            ip_call("IP_BIND", 4000),
            send("high"),  # 257.0.0.0: past 2^32
            send("low"),  # -1.0.0.2: below 0
            send("all"),  # 255.255.255.255: the control, sent
            send("ours"),  # to us, port 4000
            ip_call("IP_RECEIVE", "rbuf", 1600, WAIT),
            tryte_at("rbuf", 6),
            data=raw_datagram("high", [257, 0, 0, 0])
            + raw_datagram("low", [-1, 0, 0, 2])
            + raw_datagram("all", [255, 255, 255, 255])
            + raw_datagram("ours", [10, 0, 1, -254], 4000)
            + "\n"
            + RBUF,
        )
    )
    assert said(result) == [
        *(4000, L["E_INVAL"], L["E_INVAL"], 0),
        *(0, 7, ord("x")),
    ], result.console


def test_malformed_datagrams_never_reach_the_port():
    # Each frame goes to the network server, and on the loopback link
    # comes back to the IP server in the order sent: three datagrams for
    # port 4000 that are dropped, then a well-formed one, which is what
    # the receive gets. One of the three taken would come first, 10 long.
    evil = udp(4000, b"evil")
    result = run(
        report(
            ip_call("IP_BIND", 4000),
            put_frame("past"),
            put_frame("short"),
            put_frame("damaged"),
            put_frame("good"),
            *receive_good(),
            # A UDP length one past the packet, with no checksum to fail.
            data=frame("past", udp(4000, b"evil", length=13, csum=0))
            # Shorter than a UDP header.
            + frame("short", udp(4000, b"evil", length=7, csum=0))
            + frame("damaged", udp(4000, b"evil", csum=wrong(be_at(evil, 26))))
            + frame("good", udp(4000, b"ok"))
            + "\n"
            + RBUF,
        )
    )
    assert said(result) == [4000, 0, 0, 0, 0, *GOOD], result.console


def test_a_datagram_longer_than_datagram_max_is_dropped():
    # DATAGRAM_MAX + 1 octets of data, in a frame longer than Ethernet's
    # that a page-sized frame carries: dropped, never truncated.
    result = run(
        report(
            ip_call("IP_BIND", 4000),
            put_frame("big"),
            put_frame("good"),
            *receive_good(),
            data=frame("big", udp(4000, b"x" * (L["DATAGRAM_MAX"] + 1)))
            + frame("good", udp(4000, b"ok"))
            + "\n"
            + RBUF,
        )
    )
    assert said(result) == [4000, 0, 0, *GOOD], result.console


def test_nc_sends_to_the_echo_service_and_prints_what_comes_back():
    result = run_image(
        assemble_file(ROOT / "shell.s"),
        input="echo hello udp | nc -u 10.0.0.2 7\nnc -u 10.0.0.2\n"
        "echo x | nc -u 10.0.0.9 7\nnc -u -l 0\nnc -u -l 65536\n",
        disk=bin_disk(),
        link="loop",
        max_steps=10_000_000,
    )
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    usage = "usage: nc [-u] HOST PORT, or nc [-u] -l PORT\nsh: exit 2\n"
    assert out == (
        "$ echo hello udp | nc -u 10.0.0.2 7\nhello udp\n"
        f"$ nc -u 10.0.0.2\n{usage}"
        "$ echo x | nc -u 10.0.0.9 7\nnc: no answer\nsh: exit 1\n"
        f"$ nc -u -l 0\n{usage}"
        f"$ nc -u -l 65536\n{usage}"
        "$ \n"
    ), out


# --- TCP ---------------------------------------------------------------------


# Octets a connection holds each way: TBUF in servers/ipd's tcp.rs,
# four pages.
TBUF = 4 * L["PAGE"]
HEAP = "V_USER + 9842"  # the first tryte past a one-page image (SYS_BRK)


def heap_end(n: int) -> tuple[str, str, str]:
    """Code that gives the program a heap of whole pages, at least n
    trytes; the address n trytes before its end; and its end, from which
    nothing is mapped."""
    pages = -(-n // L["PAGE"])
    end = f"{HEAP} + {pages} * PAGE"
    code = f"""
        li    a0, SYS_BRK
        li    a1, {end}
        sys"""
    return code, f"{end} - {n}", end


def io(call: str, fd: str, buffer: str = "rbuf", n: int | str = 1600) -> str:
    """read or write on the descriptor in the register or word fd, with
    the buffer a label or an address (NOWHERE, PAGE_END)."""
    load = f"mv    a1, {fd}" if fd.startswith("s") else f"lw    a1, {fd}"
    address = "la" if buffer.isidentifier() else "li"
    return f"""
        li    a0, {call}
        {load}
        {address}    a2, {buffer}
        li    a3, {n}
        sys"""


def close(fd: str) -> str:
    return f"""
        li    a0, SYS_CLOSE
        mv    a1, {fd}
        sys"""


def test_a_connection_to_its_own_port_carries_data_both_ways():
    # One process listens, connects to itself and accepts: s1 is the
    # connecting end, s2 the accepted one.
    result = run(
        report(
            ip_call("IP_LISTEN", 9000, 0),
            ip_call("IP_CONNECT", OURS, 9000) + "\n        mv    s1, a0",
            ip_call("IP_ACCEPT")
            + "\n        mv    s2, a0\n        mv    s3, a1\n        mv    s4, a2",
            "        mv    a0, s3",  # from our own address
            "        mv    a0, s4",  # and the connecting end's port
            io("SYS_WRITE", "s1", "hello", 5),
            io("SYS_READ", "s2"),
            tryte_at("rbuf", 4),
            io("SYS_WRITE", "s2", "hello", 2),
            io("SYS_READ", "s1"),
            close("s1"),
            io("SYS_READ", "s2"),  # the end
            close("s2"),
            data='hello: .ascii "hello"\n' + RBUF,
        )
    )
    # Init has no standard input or output: the descriptors are 0 and 1.
    assert said(result) == [
        0,
        0,
        1,
        OURS,
        49152,
        5,
        5,
        ord("o"),
        2,
        2,
        0,
        0,
        0,
    ], result.console
    assert result.exit_code == 0


def test_tcp_calls_refuse_what_cannot_be_done():
    result = run(
        report(
            ip_call("IP_ACCEPT"),  # not listening
            ip_call("IP_LISTEN", 65536, 0),
            ip_call("IP_LISTEN", -1, 0),
            ip_call("IP_CONNECT", 0, 80),
            ip_call("IP_CONNECT", OURS, 0),
            ip_call("IP_CONNECT", OURS, 9000),  # nobody listens
            ip_call("IP_CONNECT", OURS + 7, 9000),  # nobody answers ARP
            ip_call("IP_CONFIG", OURS, 24, 0),
            ip_call("IP_CONNECT", 8 << 24, 80),  # no way there
        )
    )
    assert said(result) == [
        L["E_INVAL"],
        L["E_INVAL"],
        L["E_INVAL"],
        L["E_INVAL"],
        L["E_INVAL"],
        L["E_REFUSED"],
        L["E_TIMEDOUT"],
        0,
        L["E_NOROUTE"],
    ], result.console


def test_listen_limits():
    # A listener's limit may be NTCP - UNRESERVED (28) at most.
    room = L["NTCP"] - L["UNRESERVED"]
    result = run(
        report(
            ip_call("IP_LISTEN", 9000, -1),  # negative limit
            ip_call("IP_LISTEN", 0, -1),  # a stop ignores the limit
            ip_call("IP_LISTEN", 9000, room + 1),  # more than may be reserved
            ip_call("IP_LISTEN", 9000, room),  # all of it
            ip_call("IP_LISTEN", 9001, room),  # replaces its own: fits
            ip_call("IP_LISTEN", 9001, 0),  # the default
            ip_call("IP_LISTEN", 0, 0),
        )
    )
    assert said(result) == [L["E_INVAL"], 0, L["E_NOSPC"], 0, 0, 0, 0], result.console


def test_a_listen_limit_past_32_bits_is_refused():
    # A limit is a word from the client, and one past 32 bits is past what
    # may be reserved: the server once cut 2^32 + 1 to 1 and took it. And
    # it once added a limit to the others' before it compared: 2^32 - 1
    # beside the thread's 4 wrapped to 3, and was taken too. The thread
    # holds its listener in an accept while the main thread listens.
    room = L["NTCP"] - L["UNRESERVED"]
    result = run(
        report(
            ip_call("IP_LISTEN", 9000, 2**32 + 1),
            thread("t_side", "t_stack"),
            until("s8", "ST_REPLY") + "\n        li    a0, 0",
            ip_call("IP_LISTEN", 9000, 2**32 - 1),
            ip_call("IP_LISTEN", 9000, room - 4),  # what the thread's 4 leave
            data=PINFO
            + f"""
t_side: {ip_call("IP_LISTEN", 9001, 4)}
{ip_call("IP_ACCEPT")}
        li    a0, SYS_TEXIT
        sys
{stack("t_stack")}""",
        )
    )
    assert said(result) == [L["E_NOSPC"], 0, 0, L["E_NOSPC"], 0], result.console


def connect_retrying(port: int) -> str:
    """Connect to our own port, again while it is refused: the listener
    may not be listening yet. s1 = the descriptor."""
    return f"""
1:      {ip_call("IP_CONNECT", OURS, port)}
        li    t0, E_REFUSED
        beq   a0, t0, 1b
        mv    s1, a0"""


SENT = 2 * TBUF + 10_000  # octets: more than both ends' buffers hold


@pytest.mark.parametrize("pause", [0, 6_000_000], ids=["reading", "pausing"])
def test_a_stream_longer_than_the_buffers_arrives_whole_and_in_order(pause):
    # Init connects to program 1 and sends SENT octets in one write,
    # octet i being i mod 251, then closes; the child reads to the end,
    # up to TBUF + 1 at a time, and exits with the sum of each octet
    # times its position, or minus the count if not all came: a lost,
    # repeated, reordered or damaged segment changes it. A child that
    # pauses before reading lets its buffer fill and its window close,
    # with the sender's buffer full behind it, for longer than the
    # sender's timeout, so the sender probes it: its first read then
    # takes a whole buffer (it exits with what that read took if not),
    # whose last octet only the probe brings. The SYN's window is
    # 65,535, unscaled, and the windows after it count in 4 octets: with
    # this MSS and that SYN window, they leave 1 octet of room that no
    # window offers. The pause must outlast the persist timeout (3,000,000
    # is already enough on 1 and 3 harts); a shorter one fails loudly,
    # its first read one octet short.
    grow, buf, _ = heap_end(TBUF + 1)
    full = f"""
        li    t0, {TBUF}
        beq   s6, t0, 7f
        mv    a1, s6                   # its first read was not a whole buffer"""
    child = f"""
        .gp   USER_GP
        {grow}
        {ip_call("IP_LISTEN", 9000, 0)}
        {ip_call("IP_ACCEPT")}
        mv    s1, a0
        li    s4, {pause + 1}
5:      addi  s4, s4, -1
        bnez  s4, 5b
        li    s2, 0                    # s2: octets
        li    s3, 0                    # s3: their sum, weighted by position
        li    s6, -1                   # s6: what the first read took
1:      {io("SYS_READ", "s1", buf, TBUF + 1)}
        blez  a0, 3f
        bgez  s6, 6f
        mv    s6, a0
6:      li    t0, {buf}
        add   t1, t0, a0
2:      lt    t2, 0(t0)
        addi  s2, s2, 1
        mul   t2, t2, s2
        add   s3, s3, t2
        addi  t0, t0, 1
        blt   t0, t1, 2b
        j     1b
3:      mv    a1, s3
        li    t0, {SENT}
        beq   s2, t0, 4f
        sub   a1, zero, s2             # not all of it: minus what came
        j     7f
4:      {full if pause else ""}
7:      li    a0, SYS_EXIT
        sys
"""
    grow, out, _ = heap_end(SENT)
    init = f"""
        .gp   USER_GP
        {grow}
        li    t0, {out}                # octet i is i mod 251
        li    t1, 0
1:      li    t2, 251
        rem   t2, t1, t2
        add   t3, t0, t1
        st    t2, 0(t3)
        addi  t1, t1, 1
        li    t2, {SENT}
        blt   t1, t2, 1b
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s5, a0
        {connect_retrying(9000)}
        {io("SYS_WRITE", "s1", out, SENT)}
        mv    s4, a0
        {close("s1")}
        li    a0, SYS_WAIT
        mv    a1, s5
        sys
        mv    a1, s4
        li    a0, SYS_EXIT
        sys
"""
    result = run(init, child, max_steps=100_000_000)
    assert result.code_of(0) == SENT, result.console
    weighted = sum((i % 251) * (i + 1) for i in range(SENT))
    assert result.code_of(4) == weighted, result.console


def test_a_listener_that_ends_resets_what_it_did_not_accept():
    # Program 1 listens and exits without accepting: the connection init
    # made to it is reset, and init's read says so. Init tells it when the
    # connection is made (SYS_NOTIFY), rather than the child waiting a
    # number of rounds for it: how long a connect takes moves with ipd
    # (a fixed 30,000 stopped being enough on 1 hart with its send ring).
    child = f"""
        .gp   USER_GP
        {ip_call("IP_LISTEN", 9000, 0)}
        li    a0, SYS_RECEIVE          # until init says it has connected
        sys
        li    a1, 0
        li    a0, SYS_EXIT
        sys
"""
    init = f"""
        .gp   USER_GP
        li    a0, SYS_SPAWN
        li    a1, 1
        sys
        mv    s2, a0                   # the child
        {connect_retrying(9000)}
        mv    a1, s2
        li    a0, SYS_NOTIFY
        sys
        {io("SYS_READ", "s1")}
        mv    a1, a0
        li    a0, SYS_EXIT
        sys
{RBUF}
"""
    result = run(init, child)
    assert result.code_of(0) == L["E_RESET"], result.console


def test_shutdown_ends_one_direction_and_leaves_the_other():
    result = run(
        report(
            ip_call("IP_LISTEN", 9000, 0),
            ip_call("IP_CONNECT", OURS, 9000) + "\n        mv    s1, a0",
            ip_call("IP_ACCEPT") + "\n        mv    s2, a0",
            io("SYS_WRITE", "s1", "hello", 5),
            """
        li    a0, SYS_IOCALL
        mv    a1, s1
        li    a2, IO_SHUTDOWN
        sys""",
            io("SYS_WRITE", "s1", "hello", 5),  # no more writing
            io("SYS_READ", "s2"),  # what was written,
            io("SYS_READ", "s2"),  # then the end
            io("SYS_WRITE", "s2", "hello", 3),  # the other way is open
            io("SYS_READ", "s1"),
            close("s2"),
            io("SYS_READ", "s1"),  # and now ends
            close("s1"),
            data='hello: .ascii "hello"\n' + RBUF,
        )
    )
    assert said(result) == [0, 0, 1, 5, 0, L["E_PIPE"], 5, 0, 3, 3, 0, 0, 0], (
        result.console
    )


# A failed read or write takes or adds nothing, as with pipes: a read
# whose copy to the caller fails leaves the octets for the next read,
# and a write whose copy from the caller fails part way says how much
# went in before.
def fill_from(fd: str, first: int) -> str:
    """Copy descriptor fd (a register) into first to NDESC - 1: a0 = NDESC."""
    return f"""
        li    s5, {first}
1:      li    a0, SYS_DUP2
        mv    a1, {fd}
        mv    a2, s5
        sys
        addi  s5, s5, 1
        li    t0, NDESC
        blt   s5, t0, 1b
        mv    a0, s5"""


def close_fd(fd: int) -> str:
    return f"""
        li    a0, SYS_CLOSE
        li    a1, {fd}
        sys"""


LAST = L["NDESC"] - 1


def test_an_accept_with_no_descriptor_free_leaves_the_connection_queued():
    # The connection waits, established, for an accept the caller can
    # take: what came on it is still there, and the other end was never
    # reset, as it reads the answer.
    result = run(
        report(
            ip_call("IP_LISTEN", 9000, 0),
            ip_call("IP_CONNECT", OURS, 9000) + "\n        mv    s1, a0",
            io("SYS_WRITE", "s1", "hello", 5),
            fill_from("s1", 1),
            ip_call("IP_ACCEPT"),
            close_fd(LAST),
            ip_call("IP_ACCEPT") + "\n        mv    s2, a0\n        mv    s3, a1",
            "        mv    a0, s3",
            io("SYS_READ", "s2"),
            tryte_at("rbuf", 4),
            io("SYS_WRITE", "s2", "hello", 2),
            io("SYS_READ", "s1"),
            data='hello: .ascii "hello"\n' + RBUF,
        ),
        max_steps=6_000_000,
    )
    assert said(result) == [
        *(0, 0, 5, L["NDESC"], L["E_MFILE"], 0),
        *(LAST, OURS, 5, ord("o"), 2, 2),
    ], result.console


def test_a_connect_with_no_descriptor_free_sends_nothing():
    # Nothing goes on the wire: a connect to a port nobody listens on
    # would be refused only after its SYN, and a connect to the listener
    # would leave it a connection to accept. Nor is a port spent: the
    # next connection takes the one after the first's.
    result = run(
        report(
            ip_call("IP_LISTEN", 9000, 0),
            ip_call("IP_CONNECT", OURS, 9000) + "\n        mv    s1, a0",
            ip_call("IP_ACCEPT"),
            fill_from("s1", 2),
            ip_call("IP_CONNECT", OURS, 9001),
            ip_call("IP_CONNECT", OURS, 9000),
            close_fd(LAST),
            close_fd(LAST - 1),
            ip_call("IP_CONNECT", OURS, 9000),
            ip_call("IP_ACCEPT") + "\n        mv    s3, a2",
            "        mv    a0, s3",
        ),
        max_steps=6_000_000,
    )
    assert said(result) == [
        *(0, 0, 1, L["NDESC"], L["E_MFILE"], L["E_MFILE"], 0, 0),
        *(LAST - 1, LAST, 49153),
    ], result.console


def test_two_threads_connect_at_once_each_with_its_own_descriptor():
    # The thread's connect waits for ARP that never answers, its
    # descriptor 0 reserved meanwhile; the first thread's connect takes
    # the next, and works. The thread's fails, and 0 is free again.
    result = run(
        report(
            ip_call("IP_LISTEN", 9000, 0),
            thread("t_side", "t_stack"),
            until("s8", "ST_REPLY") + "\n        li    a0, 0",
            ip_call("IP_CONNECT", OURS, 9000),
            ip_call("IP_ACCEPT"),
            JOIN + "\n        mv    a0, a1",
            sys("SYS_DUP2", 1, 0),
            data=PINFO
            + f"""
t_side: {ip_call("IP_CONNECT", OURS + 7, 9000)}
        mv    a1, a0                   # thread_exit with what it answered
        li    a0, SYS_TEXIT
        sys
{stack("t_stack")}""",
        )
    )
    assert said(result) == [0, 0, 0, 1, 2, L["E_TIMEDOUT"], 0], result.console


def test_a_tcp_read_that_cannot_copy_out_leaves_the_octets():
    # s1 closes after writing, so each read finds the octets or the end
    # and none waits for ever.
    result = run(
        report(
            ip_call("IP_LISTEN", 9000, 0),
            ip_call("IP_CONNECT", OURS, 9000) + "\n        mv    s1, a0",
            ip_call("IP_ACCEPT") + "\n        mv    s2, a0",
            io("SYS_WRITE", "s1", "hello", 5),
            close("s1"),
            io("SYS_READ", "s2", NOWHERE, 5),
            io("SYS_READ", "s2", PAGE_END, 5),  # its first tryte is the caller's
            io("SYS_READ", "s2"),
            tryte_at("rbuf", 4),
            io("SYS_READ", "s2"),  # then the end
            close("s2"),
            data='hello: .ascii "hello"\n' + RBUF,
        )
    )
    assert said(result) == [
        *(0, 0, 1, 5, 0),
        *(L["E_FAULT"], L["E_FAULT"], 5, ord("o"), 0, 0),
    ], result.console


FAR = 1 << 40  # an address past what an i32 holds: no process has it
WRAP = 1 << 32  # what an i32 cut drops: rbuf + WRAP, cut, would be rbuf


def test_read_into_a_faulting_buffer():
    # A read into a buffer outside the caller, far past its address space
    # either way, is E_FAULT and takes nothing: the next read, into a good
    # buffer, gets the octets (asking for FAR, a word past an i32: what
    # there is), and the connection lives on, carrying data the other way
    # and then its end. A buffer 2^32 past a good one is as far: whole
    # words reach the kernel (#241), not the good buffer they cut to.
    result = run(
        report(
            ip_call("IP_LISTEN", 9000, 0),
            ip_call("IP_CONNECT", OURS, 9000) + "\n        mv    s1, a0",
            ip_call("IP_ACCEPT") + "\n        mv    s2, a0",
            io("SYS_WRITE", "s1", f"hello + {WRAP}", 5),
            io("SYS_WRITE", "s1", "hello", 5),
            io("SYS_READ", "s2", str(FAR), 5),
            io("SYS_READ", "s2", str(-FAR), 5),
            io("SYS_READ", "s2", f"rbuf + {WRAP}", 5),
            io("SYS_READ", "s2", "rbuf", FAR),
            tryte_at("rbuf", 4),
            io("SYS_WRITE", "s2", "hello", 2),
            io("SYS_READ", "s1"),
            close("s1"),
            io("SYS_READ", "s2"),  # the end
            close("s2"),
            data='hello: .ascii "hello"\n' + RBUF,
        )
    )
    assert said(result) == [
        *(0, 0, 1, L["E_FAULT"], 5),
        *(L["E_FAULT"], L["E_FAULT"], L["E_FAULT"], 5, ord("o"), 2, 2, 0, 0, 0),
    ], result.console


WORD_MAX = (3**27 - 1) // 2  # the largest word


def test_a_buffer_at_a_words_end_faults():
    # ipd passes a client's buffer address on whole (#241), so the
    # kernel sees the ends of the word range too: each is E_FAULT and
    # takes nothing, and the octets still come to a good buffer.
    result = run(
        report(
            ip_call("IP_LISTEN", 9000, 0),
            ip_call("IP_CONNECT", OURS, 9000) + "\n        mv    s1, a0",
            ip_call("IP_ACCEPT") + "\n        mv    s2, a0",
            io("SYS_WRITE", "s1", str(WORD_MAX), 5),
            io("SYS_WRITE", "s1", str(WORD_MAX - 2), 5),
            io("SYS_WRITE", "s1", str(-WORD_MAX), 5),
            io("SYS_WRITE", "s1", "hello", 5),
            io("SYS_READ", "s2", str(WORD_MAX), 5),
            io("SYS_READ", "s2", str(-WORD_MAX), 5),
            io("SYS_READ", "s2", "rbuf", 5),
            tryte_at("rbuf", 4),
            close("s1"),
            close("s2"),
            data='hello: .ascii "hello"\n' + RBUF,
        )
    )
    assert said(result) == [
        *(0, 0, 1, L["E_FAULT"], L["E_FAULT"], L["E_FAULT"], 5),
        *(L["E_FAULT"], L["E_FAULT"], 5, ord("o"), 0, 0),
    ], result.console


def read_all(fd: str, buffer: str, n: int) -> str:
    """Read from descriptor fd (a register) into buffer until n octets
    have come, or the end: a0 = how many came. The other end's window may
    hold back its last few octets until a read makes room: scaled, it
    counts 4 octets, so it offers up to 3 fewer than the room."""
    return f"""
        li    s6, 0                    # s6: octets read
4:      li    a0, SYS_READ
        mv    a1, {fd}
        li    a2, {buffer}
        add   a2, a2, s6
        li    a3, {n}
        sub   a3, a3, s6
        sys
        blez  a0, 5f
        add   s6, s6, a0
        li    t0, {n}
        blt   s6, t0, 4b
5:      mv    a0, s6"""


def test_a_tcp_write_whose_copy_in_fails_part_way_says_how_much_went_in():
    # From TBUF octets before the end of the heap, a write of more than
    # TBUF: the first TBUF go in at once, and once they are acknowledged
    # the copy of the rest fails at the heap's end. A write whose first
    # copy fails put nothing in, and is E_FAULT. What went in is read
    # back into where it came from.
    tbuf = TBUF
    grow, big, end = heap_end(tbuf)
    result = run(
        report(
            grow + ip_call("IP_LISTEN", 9000, 0),
            ip_call("IP_CONNECT", OURS, 9000) + "\n        mv    s1, a0",
            ip_call("IP_ACCEPT") + "\n        mv    s2, a0",
            io("SYS_WRITE", "s1", end, 5),
            io("SYS_WRITE", "s1", big, tbuf + 100),
            read_all("s2", big, tbuf),  # what went in,
            close("s1"),
            io("SYS_READ", "s2", big, tbuf),  # and nothing more
            close("s2"),
        )
    )
    assert said(result) == [0, 0, 1, L["E_FAULT"], tbuf, tbuf, 0, 0, 0], result.console


def test_a_tcp_write_held_when_the_connection_resets_says_how_much_went_in():
    # Program 1 listens and, at init's go, ends without accepting, which
    # resets the connection program 2 made to it. Program 2 connects,
    # then at init's go writes more than its buffer and the other end's
    # window take, so the write is held with some of it in: one buffer's
    # worth, or up to two once the first is acknowledged (a scaled window
    # offers up to 3 octets fewer than its room). Init has program 1
    # end once the write is held. The write answers how much went in;
    # the next write, with none in, and the next read are E_RESET. The
    # write is from the end of the program's heap: a buffer of its own
    # would make its image more than a page.
    tbuf = TBUF
    held = 2 * tbuf + 1000  # more than our buffer and the other end's window
    grow, source, _ = heap_end(held)
    listener = f"""
        .gp   USER_GP
        {ip_call("IP_LISTEN", 9000, 0)}
        {GO}
        li    a1, 0
        {EXIT}
"""
    writer = report(
        grow + connect_retrying(9000),
        GO + "\n        mv    a0, a1",  # init's word, 1
        io("SYS_WRITE", "s1", source, held),
        io("SYS_WRITE", "s1", "buf", 5),
        io("SYS_READ", "s1", "buf", 5),
    )
    init = f"""
        .gp   USER_GP
        {spawn(1, "s1")}
        {spawn(2, "s2")}
        {until("s2", "ST_RECV")}
        {go("s2")}
        {until("s2", "ST_REPLY")}
        {go("s1")}
        {wait_for("s2")}
        {wait_for("s1")}
        li    a1, 0
        {EXIT}
{PINFO}
"""
    said_ = said(run(init, listener, writer))
    assert said_[:2] == [0, 1] and said_[3:] == [L["E_RESET"]] * 2, said_
    assert said_[2] == tbuf or 2 * tbuf - 3 <= said_[2] <= 2 * tbuf, said_


ECHOED = 100_000  # octets: more than a buffer, so each ring wraps


def test_the_echo_service_returns_more_than_its_buffers():
    # Init sends the echo service ECHOED octets, octet i being i mod 251,
    # 4,000 at a time, and reads each 4,000 back before sending more,
    # comparing them with what it sent: it exits with how many came back,
    # or minus one less the position of the first that is wrong (or what a
    # write or read answered, which is not 4,000).
    grow, _, _ = heap_end(8000)
    out, back = HEAP, f"{HEAP} + 4000"
    result = run(
        f"""
        .gp   USER_GP
        {grow}
        {ip_call("IP_CONNECT", OURS, 7)}
        mv    s1, a0
        bltz  a0, 9f
        li    s5, 0                    # s5: octets sent so far
1:      li    t0, {out}                # the next 4,000
        li    t1, 0
2:      add   t2, s5, t1
        li    t3, 251
        rem   t2, t2, t3
        add   t3, t0, t1
        st    t2, 0(t3)
        addi  t1, t1, 1
        li    t3, 4000
        blt   t1, t3, 2b
        {io("SYS_WRITE", "s1", out, 4000)}
        li    t0, 4000
        bne   a0, t0, 9f
        li    s6, 0                    # s6: octets back of these
3:      li    a0, SYS_READ
        mv    a1, s1
        li    a2, {back}
        add   a2, a2, s6
        li    a3, 4000
        sub   a3, a3, s6
        sys
        blez  a0, 9f
        add   s6, s6, a0
        li    t0, 4000
        blt   s6, t0, 3b
        li    t1, 0                    # the same?
4:      li    t0, {out}
        add   t0, t0, t1
        lt    t2, 0(t0)
        li    t0, {back}
        add   t0, t0, t1
        lt    t3, 0(t0)
        beq   t2, t3, 5f
        add   a0, s5, t1
        addi  a0, a0, 1
        sub   a0, zero, a0
        j     9f
5:      addi  t1, t1, 1
        li    t0, 4000
        blt   t1, t0, 4b
        add   s5, s5, t1
        li    t0, {ECHOED}
        blt   s5, t0, 1b
        mv    a0, s5
9:      {exit_with("a0")}
""",
        max_steps=200_000_000,
    )
    assert result.code_of(0) == ECHOED, result.console


PAT = HEAP  # 2 * TBUF - 1,000 octets, octet i being i mod 251,
RECV = f"{HEAP} + {2 * TBUF - 1000}"  # and room for TBUF read back


def fill_pattern(n: int) -> str:
    """Octet i of the n at PAT is i mod 251: a0 = 0."""
    return f"""
        li    t1, 0
1:      li    t2, 251
        rem   t2, t1, t2
        li    t0, {PAT}
        add   t0, t0, t1
        st    t2, 0(t0)
        addi  t1, t1, 1
        li    t0, {n}
        blt   t1, t0, 1b
        li    a0, 0"""


def same(a: str, b: str, n: int) -> str:
    """Compare the n octets at a and b: a0 = -1 if they are the same, else
    the offset of the first that differs."""
    return f"""
        li    t1, 0
1:      li    t0, {a}
        add   t0, t0, t1
        lt    t2, 0(t0)
        li    t0, {b}
        add   t0, t0, t1
        lt    t3, 0(t0)
        bne   t2, t3, 2f
        addi  t1, t1, 1
        li    t0, {n}
        blt   t1, t0, 1b
        li    t1, -1
2:      mv    a0, t1"""


def test_a_transfer_across_the_rings_ends_arrives_whole():
    # s2 sends s1 4,000 octets, which wait unread at the start of s1's
    # receive ring. s1 then sends TBUF - 1,000, which s2 reads, so both
    # s1's send ring and s2's receive ring start 1,000 octets before
    # their ends. A ping, whose reply comes after s2's last ACK on the
    # loop, makes sure s1's send ring is empty, so the next write, a
    # whole ring of TBUF, goes in at once and fills it: 1,000 octets to
    # the end, the rest from the start up to them. s2 reads those (its
    # receive ring wraps the same way), and s1 its 4,000, each checked
    # octet for octet. A ring that ran on past its end would put s1's
    # octets over the 4,000 waiting in its receive ring, which comes
    # next in memory; one whose second piece started anywhere but its
    # first octet would put the last of them over the first piece.
    tbuf = TBUF
    first = tbuf - 1000
    grow, _, _ = heap_end(3 * tbuf - 1000)
    result = run(
        report(
            grow + fill_pattern(first + tbuf),
            ip_call("IP_LISTEN", 9000, 0),
            ip_call("IP_CONNECT", OURS, 9000) + "\n        mv    s1, a0",
            ip_call("IP_ACCEPT") + "\n        mv    s2, a0",
            io("SYS_WRITE", "s2", PAT, 4000),
            io("SYS_WRITE", "s1", PAT, first),
            read_all("s2", RECV, first),
            same(RECV, PAT, first),
            ping(OURS),
            io("SYS_WRITE", "s1", f"{PAT} + {first}", tbuf),
            read_all("s2", RECV, tbuf),
            same(RECV, f"{PAT} + {first}", tbuf),
            read_all("s1", RECV, 4000),
            same(RECV, PAT, 4000),
            close("s1"),
            close("s2"),
        ),
        max_steps=100_000_000,
    )
    assert said(result) == [
        *(0, 0, 0, 1),
        *(4000, first, first, -1, 1),
        *(tbuf, tbuf, -1),
        *(4000, -1, 0, 0),
    ], result.console


# A file of 75 lines, 3,000 octets, which comes back whole through the
# echo service (streams past a buffer are the tests above).
LONG = "".join(f"line {i:02} {'x' * 31}\n" for i in range(75))


def test_nc_talks_tcp_to_the_echo_service():
    result = run_image(
        assemble_file(ROOT / "shell.s"),
        input="echo hello tcp | nc 10.0.0.2 7\ncat t | nc 10.0.0.2 7 | wc\n"
        "cat t | wc\necho x | nc 10.0.0.2 9000\n"
        "echo x | nc 10.0.0.9 7\nnc 10.0.0.2\n",
        disk=bin_disk(t=LONG),
        link="loop",
        max_steps=30_000_000,
    )
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    lines = out.split("\n")
    assert lines[:2] == ["$ echo hello tcp | nc 10.0.0.2 7", "hello tcp"], out
    # The whole file comes back, as long as it went.
    assert lines[3] == lines[5] == "75 225 3000", out
    assert "\n".join(lines[6:]) == (
        "$ echo x | nc 10.0.0.2 9000\nnc: connection refused\nsh: exit 1\n"
        "$ echo x | nc 10.0.0.9 7\nnc: no answer\nsh: exit 1\n"
        "$ nc 10.0.0.2\nusage: nc [-u] HOST PORT, or nc [-u] -l PORT\n"
        "sh: exit 2\n$ \n"
    ), out


# --- page-sized frames, window scaling, buffers from the heap ----------------
# A peer of the test's own (tests/tcp_peer.py)
# opens a connection with the options each test chooses, to a program
# that sends it TO_PEER octets and closes.

TO_PEER = 200_000
MSS = L["FRAME_MAX"] - 54  # what a page-sized frame carries past the headers
PATTERN = bytes(i % 251 for i in range(TO_PEER))


def send_to_peer() -> str:
    """Init: fill a heap of TO_PEER octets, octet i being i mod 251, take a
    connection to port 9000, write them all in one write, close, and
    exit with what the write answered."""
    grow, start, _ = heap_end(TO_PEER)
    return f"""
        .gp   USER_GP
        {grow}
        li    t0, {start}
        li    t1, 0                    # t1: octets written,
        li    t2, 0                    # t2: the next, mod 251
1:      st    t2, 0(t0)
        addi  t0, t0, 1
        addi  t2, t2, 1
        li    t3, 251
        blt   t2, t3, 2f
        li    t2, 0
2:      addi  t1, t1, 1
        li    t3, {TO_PEER}
        blt   t1, t3, 1b
        {ip_call("IP_LISTEN", 9000, 0)}
        {ip_call("IP_ACCEPT")}
        mv    s1, a0
        {io("SYS_WRITE", "s1", start, TO_PEER)}
        mv    s4, a0
        {close("s1")}
        {exit_with("s4")}
"""


def transfer(**options) -> tcp_peer.Peer:
    """TO_PEER octets from the machine to a peer whose SYN and windows say
    what options give (tcp_peer.Peer's fields), checked to have come
    whole: the peer, with what it saw."""
    image = build(send_to_peer(), ip=True)
    peer = None

    def talk(wire):
        nonlocal peer
        peer = tcp_peer.Peer(wire, 9000, **options)
        peer.open()
        peer.take()

    result = tcp_peer.run_with_peer(image, build_ram_pages(image, False), talk)
    assert result.code_of(0) == TO_PEER, result.console
    assert peer.data == PATTERN, len(peer.data)
    return peer


def sizes(peer: tcp_peer.Peer) -> list[int]:
    return [len(s.data) for s in peer.segments if s.data]


def test_page_sized_segments_with_a_scaled_window():
    # The peer says MSS 19,629 and window scale 3, and offers 9,000 << 3
    # = 72,000 octets, less than the 78,732 a connection holds: so
    # exactly that many are out at once, which no other shift gives.
    peer = transfer(mss=MSS, ws=3, window=9000)
    syn = peer.synack
    # Our MSS and shift; a SYN's window is never scaled: as much as the
    # field holds.
    assert (syn.mss, syn.ws, syn.window) == (MSS, 2, 65_535), syn
    got = sizes(peer)
    assert max(got) == MSS, got
    # Most of it in whole segments: only the last before each full window
    # is cut short.
    assert sum(n for n in got if n == MSS) >= 0.75 * TO_PEER, got
    assert peer.flight == 9000 << 3, peer.flight
    # Every window after the SYN counts 4 octets: the room, 4 pages.
    assert set(peer.windows) == {TBUF >> 2}, set(peer.windows)


def test_a_peer_without_window_scaling_gets_plain_windows():
    peer = transfer(mss=MSS, ws=None, window=30_000)
    syn = peer.synack
    assert (syn.mss, syn.ws, syn.window) == (MSS, None, 65_535), syn
    # Its window is octets: 30,000 out at once, no more.
    assert peer.flight == 30_000, peer.flight
    # Ours is octets too: the room, as much as the field holds.
    assert set(peer.windows) == {65_535}, set(peer.windows)
    assert max(sizes(peer)) == MSS


@pytest.mark.parametrize("mss", [None, 1460], ids=["no-mss", "mss-1460"])
def test_a_peer_with_a_1460_mss_gets_1460_octet_segments(mss):
    # Without the option, a segment is 536 octets (RFC 9293).
    peer = transfer(mss=mss, ws=3, window=9000)
    assert max(sizes(peer)) == (mss or 536), sizes(peer)
    assert peer.flight == 9000 << 3, peer.flight


@pytest.mark.parametrize("shift", [15, 255])
def test_a_shift_above_14_is_clamped(shift):
    # A window of 4 shifted by 14 is 65,536, less than a connection
    # holds; shifted by 15, or by 255 masked to the word, it would not be.
    peer = transfer(mss=MSS, ws=shift, window=4)
    assert peer.synack.ws == 2
    assert peer.flight == 4 << 14, peer.flight


def test_zero_window_with_scaling_probes_and_resumes():
    # Once the first window's worth has come the peer closes its window,
    # and opens it again once two probes have come: one octet each, which
    # it does not take. Everything then comes, whole and in order.
    peer = transfer(mss=MSS, ws=3, window=9000, close_at=9000 << 3, probes_wanted=2)
    assert len(peer.probes) >= 2
    assert {len(p.data) for p in peer.probes} == {1}
    # The first probe is the octet after the window (sequence number 0 is
    # the SYN's).
    assert peer.probes[0].seq == 1 + (9000 << 3)


def until_reset(peer: tcp_peer.Peer) -> tuple[int, int]:
    """Answer every segment with data, taking an octet of it if the peer's
    window is open, until ipd resets the connection: how many were
    answered, and how far past what the peer expects the reset is. A peer
    the host holds up for 60 ms, as the guest spins, answers nothing for
    all of ipd's TRIES and is reset for that: then few were answered."""
    answered = 0
    end = time.monotonic() + 30
    while time.monotonic() < end:
        seg = peer.next(1.0)
        if seg is None:
            continue
        if seg.flags & tcp_peer.F_RST:
            return answered, seg.seq - peer.rcv
        if seg.data:
            if peer.window and seg.seq == peer.rcv:
                peer.rcv += 1
            time.sleep(0.002)  # 50,000 octets one by one take longer than CLOSING
            peer.send(tcp_peer.F_ACK, peer.nxt)
            answered += 1
    raise AssertionError(f"not reset after {answered} answers")


@pytest.mark.parametrize("window", [0, 1], ids=["closed", "one-octet"])
def test_a_closed_connection_is_given_up_on_whatever_its_peer_answers(window):
    # The program has closed, with octets left to send, and the peer
    # answers all that comes, taking none of it, or an octet at a time:
    # ipd resets the connection once CLOSING (tryst/ipd/tcb.tst) has
    # passed. With --clock real time is a microsecond a tick, and the
    # program spins, so that the five minutes take seconds of the host's.
    # Some 62 probes, or 400 octets, go in that time; a run with fewer
    # answers is made again (until_reset).
    enough = 100 if window else 50
    grow, start, _ = heap_end(50_000)
    image = build(
        f"""
        .gp   USER_GP
        {grow}
        {ip_call("IP_LISTEN", 9000, 0)}
        {ip_call("IP_ACCEPT")}
        mv    s1, a0
        {io("SYS_WRITE", "s1", start, 50_000)}
        {close("s1")}
        li    t0, 200000000            # two steps each: 400,000,000 ticks
1:      addi  t0, t0, -1
        bnez  t0, 1b
        {exit_with("zero")}
""",
        ip=True,
    )
    answered = 0
    reset = None  # how far past what the peer expects the reset is

    def talk(wire):
        nonlocal answered, reset
        peer = tcp_peer.Peer(wire, 9000, ws=None, window=window)
        peer.open()
        answered, reset = until_reset(peer)

    for _ in range(5):
        tcp_peer.run_with_peer(
            image, build_ram_pages(image, False), talk, options=("--clock", "0")
        )
        if answered >= enough:
            break
    assert answered >= enough
    # In its window, or it drops the reset (RFC 9293, 3.10.7.4).
    assert 0 <= reset <= window


def test_a_write_held_as_its_connection_closes_does_not_reach_the_next(monkeypatch):
    # One thread waits in a write, the peer's window being closed, as
    # another closes the connection. The write is answered then, with how
    # much went in (what a connection holds): held on, it would put its
    # octets in the next connection to get the entry, to which the
    # program writes nothing.
    grow, start, _ = heap_end(150_000)
    image = build(
        f"""
        .gp   USER_GP
        {grow}
        {ip_call("IP_LISTEN", 9000, 0)}
        {ip_call("IP_ACCEPT")}
        mv    s1, a0
        li    a0, SYS_THREAD
        la    a1, writer
        li    a2, V_USER - 3000
        mv    a3, s1
        li    a4, 0
        sys
        mv    s2, a0
        li    t0, 3000000              # until it waits
1:      addi  t0, t0, -1
        bnez  t0, 1b
        {close("s1")}
        li    t0, 200000000            # past CLOSING
2:      addi  t0, t0, -1
        bnez  t0, 2b
        {ip_call("IP_ACCEPT")}
        li    t0, 50000000             # time for what would come
3:      addi  t0, t0, -1
        bnez  t0, 3b
        li    a0, SYS_JOIN
        mv    a1, s2
        li    a2, JOIN_WAIT
        sys
        mv    s3, a1
        {exit_with("s3")}
writer: .gp   USER_GP
        mv    s1, a0
        {io("SYS_WRITE", "s1", start, 150_000)}
        mv    a1, a0
        li    a0, SYS_TEXIT
        sys
""",
        ip=True,
    )
    answered = 0
    got = None

    def talk(wire):
        nonlocal answered, got
        monkeypatch.setattr(tcp_peer, "PORT", 1000)
        first = tcp_peer.Peer(wire, 9000, ws=None, window=0)
        first.open()
        answered, _ = until_reset(first)
        monkeypatch.setattr(tcp_peer, "PORT", 1001)
        second = tcp_peer.Peer(wire, 9000, ws=None, window=9000)
        second.open()
        got = second.take()

    for _ in range(5):
        result = tcp_peer.run_with_peer(
            image, build_ram_pages(image, False), talk, options=("--clock", "0")
        )
        if answered >= 50:  # else reset for its TRIES, which answers the write
            break
    assert answered >= 50
    assert got == b""
    assert result.code_of(0) == TBUF, result.console


@pytest.mark.parametrize("wait", [200, 1000, 5000])
def test_a_read_taken_after_the_close_is_answered(wait):
    # ipd is busy sending what a write put in, as one thread calls read on
    # another connection and a second closes it. receive gives ipd the
    # notice of the close before the call that came earlier.
    grow, start, _ = heap_end(78_000)
    result = run(
        f"""
        .gp   USER_GP
        {grow}
        {ip_call("IP_LISTEN", 9000, 0)}
        {ip_call("IP_CONNECT", OURS, 9000)}
        mv    s1, a0
        {ip_call("IP_ACCEPT")}
        mv    s2, a0
        {ip_call("IP_CONNECT", OURS, 9000)}
        mv    s3, a0
        {ip_call("IP_ACCEPT")}
        mv    s4, a0
        li    a0, SYS_THREAD
        la    a1, reader
        li    a2, V_USER - 3000
        mv    a3, s1
        li    a4, 0
        sys
        mv    s5, a0
        li    t0, 200000
1:      addi  t0, t0, -1
        bnez  t0, 1b
        {io("SYS_WRITE", "s3", start, 78_000)}
        li    t0, 1
        la    t1, go
        sw    t0, 0(t1)
2:      la    t1, going
        lw    t0, 0(t1)
        beqz  t0, 2b
        li    t0, {wait}
3:      addi  t0, t0, -1
        bnez  t0, 3b
        {close("s1")}
        li    a0, SYS_JOIN
        mv    a1, s5
        li    a2, JOIN_WAIT
        sys
        mv    s6, a1
        {exit_with("s6")}
reader: .gp   USER_GP
        mv    s1, a0
4:      la    t1, go
        lw    t0, 0(t1)
        beqz  t0, 4b
        li    t0, 1
        la    t1, going
        sw    t0, 0(t1)
        {io("SYS_READ", "s1", "rbuf", 100)}
        mv    a1, a0
        li    a0, SYS_TEXIT
        sys
        .align 1
go:     .word 0
going:  .word 0
rbuf:   .zero 200
""",
        max_steps=100_000_000,
    )
    assert result.code_of(0) == L["E_BADF"], result.console


def ipd_pages() -> str:
    """a0 = the pages the IP server, process 2, holds (heap included)."""
    return """
        li    a0, SYS_PROC
        li    a1, 2
        la    a2, pinfo
        sys
        lw    a0, pinfo + PI_PAGES"""


def connect_and_close() -> str:
    """A connection to our own port 9000, accepted, then closed both
    ways, then a ping. The ping is no barrier for TCP: its frame leaves
    from the IP server's own thread and TCP's from its sender's
    (tryst/ipd/tx.tst), and the network server takes the two in turn, so
    the last segments may still be on their way when it comes back. The
    next connect's SYN is queued behind them, so a loop of these still
    opens each connection after the last has closed."""
    return f"""
        {ip_call("IP_CONNECT", OURS, 9000)}
        mv    s1, a0
        {ip_call("IP_ACCEPT")}
        mv    s2, a0
        {close("s1")}
        {io("SYS_READ", "s2")}
        {close("s2")}
        {ping(OURS)}"""


def test_buffers_are_reused():
    # A connection's buffers come from the heap when it first needs them:
    # the first connection's pair at startup, and the second end of a
    # connection to our own port takes another. Twenty connections
    # opened and closed one at a time take nothing more: each reuses the
    # buffers the one before gave back.
    result = run(
        report(
            ip_call("IP_LISTEN", 9000, 0) + ipd_pages(),  # once it serves
            connect_and_close() + ipd_pages(),
            "        li    s5, 19\n3:"
            + connect_and_close()
            + "\n        addi  s5, s5, -1\n        bnez  s5, 3b"
            + ipd_pages(),
            data=PINFO + RBUF,
        ),
        max_steps=60_000_000,
    )
    pages = said(result)  # before, after the first and after the twentieth
    assert len(pages) == 3 and pages[0] < pages[1] == pages[2], result.console


# --- names -------------------------------------------------------------------

DNSD = ROOT / "tests" / "dnsd.tc"  # a name server with a fixed table


def test_names_resolve_through_the_name_server():
    # dnsd serves on the machine's own address while the program after it
    # in the pipe resolves; dnsd ARGS feeds that program ARGS.
    result = run_image(
        assemble_file(ROOT / "shell.s"),
        input="dnsd | host example.test 10.0.0.2\n"
        "dnsd | host nx.test 10.0.0.2\n"
        "host ours.test\n"
        "ifconfig nameserver 10.0.0.2\n"
        "dnsd | host ours.test\n"
        "dnsd | ping ours.test 1\n"
        "dnsd over tcp | nc ours.test 7\n"
        "host ours.test\n"
        "host bad..name\nhost\n",
        disk=bin_disk(programs=(DNSD,)),
        link="loop",
        max_steps=60_000_000,
    )
    assert result.exit_code == 0, result.console
    out = re.sub(r"trylobite: [^\n]*\n", "", result.after_boot)
    assert re.fullmatch(
        r"\$ dnsd \| host example\.test 10\.0\.0\.2\n"
        r"example\.test has address 192\.0\.2\.7\n"
        r"example\.test has address 192\.0\.2\.8\n"
        r"\$ dnsd \| host nx\.test 10\.0\.0\.2\n"
        r"host: nx\.test: no such host\nsh: exit 1\n"
        # Nothing answers for 10.0.0.3, the name server until set, on a loop.
        r"\$ host ours\.test\n"
        r"host: ours\.test: the name server did not answer\nsh: exit 1\n"
        r"\$ ifconfig nameserver 10\.0\.0\.2\n"
        r"\$ dnsd \| host ours\.test\n"
        r"ours\.test has address 10\.0\.0\.2\n"
        r"\$ dnsd \| ping ours\.test 1\n"
        r"reply from ours\.test: seq 1, \d+\.\d{3} ms\n"
        r"\$ dnsd over tcp \| nc ours\.test 7\n"
        r"over tcp\n"
        # With no name server running, the questions go unanswered.
        r"\$ host ours\.test\n"
        r"host: ours\.test: the name server did not answer\nsh: exit 1\n"
        r"\$ host bad\.\.name\nhost: bad\.\.name: not a host name\nsh: exit 1\n"
        r"\$ host\nusage: host NAME \[SERVER\]\nsh: exit 2\n"
        r"\$ \n",
        out,
    ), out


def test_the_name_server_setting_is_kept_and_checked():
    result = run(
        report(
            ip_call("IP_NAMESERVER", "NS_KEEP"),
            ip_call("IP_NAMESERVER", 0),
            ip_call("IP_NAMESERVER", 5),
            ip_call("IP_NAMESERVER", "NS_KEEP"),
            ip_call("IP_NAMESERVER", 1 << 32),
            ip_call("IP_NAMESERVER", "NS_KEEP"),
        )
    )
    assert said(result) == [(10 << 24) + 3, (10 << 24) + 3, 0, 5, -10, 5], (
        result.console
    )
