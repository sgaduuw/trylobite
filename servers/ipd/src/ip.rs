//! IPv4 and ICMP: the checks a packet passes before it is looked at, the
//! header of one sent, routing, and ICMP echo both ways: the server
//! answers pings, and IP_PING sends one for a client, one at a time, as
//! the assembly server's ip_ipv4, ip_pong, ip_ping, ip_echo, ip_iphead
//! and ip_route did.

use crate::frame::{self, DST, Frame, HDR, Mac, SRC, T_IP, TYPE};
use crate::layout::*;
use crate::{Server, Time, arp, sys, tcp, udp};

/// An IPv4 header after the Ethernet header: version and length,
const VHL: usize = HDR;
const TOS: usize = 15;
const TOTAL: usize = 16;
const IDENT: usize = 18;
const FRAG: usize = 20;
const TTLAT: usize = 22;
const PROTO: usize = 23;
const CSUM: usize = 24;
pub const ISRC: usize = 26;
const IDST: usize = 30;
/// past a header without options, where what one carries starts.
pub const IHDR: usize = 34;

/// The protocols: ICMP, and UDP, the one a packet to everyone may carry.
const ICMP: u32 = 1;
pub const UDP: u32 = 17;
const TTL: u32 = 64;

/// 2^32: addresses are below it.
pub const LIMIT: i64 = 1 << 32;
/// 255.255.255.255, every host on the wire.
pub const EVERYONE: u32 = 0xffff_ffff;

/// An ICMP message, from its start: its type (8 an echo request, 0 its
/// reply) and code, checksum, identifier, sequence number and data.
const CTYPE: usize = 0;
const CCSUM: usize = 2;
const CID: usize = 4;
const CSEQ: usize = 6;
const CDATA: usize = 8;
const ECHO_REQUEST: u32 = 8;
const ECHO_REPLY: u32 = 0;
/// Octets of data a ping carries: 0, 1, 2, ...
const DATA: usize = 56;

/// The ping under way: the client that asked, the address, sequence
/// number and hop, whether it waits for the hop's Ethernet address (else
/// for the echo reply), when the request went (the clock's low word) and
/// when it runs out of time.
#[derive(Clone, Copy)]
pub struct Ping {
    pub pid: i64,
    target: u32,
    seq: u32,
    hop: u32,
    arp: bool,
    start: i64,
    pub dead: Time,
}

/// The hop on the way to `addr`: itself if it is on our network, else
/// the gateway; None if there is none.
pub fn route(srv: &Server, addr: u32) -> Option<u32> {
    let host = 32 - srv.prefix; // the bits of the host part
    if addr.checked_shr(host).unwrap_or(0) == srv.addr.checked_shr(host).unwrap_or(0) {
        Some(addr)
    } else if srv.gateway > 0 {
        Some(srv.gateway)
    } else {
        None
    }
}

/// Write `Frame::SEND`'s Ethernet and IPv4 headers, without options: a
/// packet to `dst` at Ethernet address `to`, of protocol `proto`, carrying
/// the `len` octets that follow the header.
fn head(srv: &mut Server, to: Mac, dst: u32, proto: u32, len: usize) {
    let f = Frame::SEND;
    f.put_mac(DST, to);
    f.put_mac(SRC, srv.mac);
    f.put_n(TYPE, T_IP, 2);
    f.put(VHL, 0x45); // version 4, five words long
    f.put(TOS, 0);
    f.put_n(TOTAL, (IHDR - HDR + len) as u32, 2);
    f.put_n(IDENT, srv.ident, 2);
    srv.ident = (srv.ident + 1) & 0xffff;
    f.put_n(FRAG, 0, 2);
    f.put(TTLAT, TTL);
    f.put(PROTO, proto);
    f.put_n(CSUM, 0, 2);
    f.put_n(ISRC, srv.addr, 4);
    f.put_n(IDST, dst, 4);
    let sum = f.sum(HDR, IHDR - HDR, 0);
    f.put_n(CSUM, sum as u32, 2);
}

/// Send what `Frame::SEND` holds from `IHDR`, `len` octets of protocol
/// `proto`, to `dst` at Ethernet address `to`: what the send said when it
/// failed.
pub fn send(srv: &mut Server, to: Mac, dst: u32, proto: u32, len: usize) -> Result<(), i64> {
    head(srv, to, dst, proto, len);
    frame::send(srv.net, IHDR + len)
}

/// An IPv4 packet in `Frame::RECV`, `len` octets long, `HDR` of them at
/// least. Only ICMP, UDP and TCP to our own address are for us, and UDP to
/// everyone; a packet longer than its frame, or with a header shorter than
/// one or longer than the packet, or damaged, is dropped.
pub fn input(srv: &mut Server, len: usize) {
    let f = Frame::RECV;
    if len < IHDR {
        return;
    }
    let vhl = f.get(VHL);
    if vhl >> 4 != 4 {
        return;
    }
    let ihl = (vhl & 15) as usize * 4; // the header's length
    if ihl < IHDR - HDR {
        return;
    }
    let total = f.get_n(TOTAL, 2) as usize; // the packet's
    if total < ihl || total > len - HDR {
        return;
    }
    let dst = f.get_n(IDST, 4);
    let proto = f.get(PROTO);
    if dst != srv.addr && (dst != EVERYONE || proto != UDP) {
        return;
    }
    if f.sum(HDR, ihl, 0) != 0 {
        return; // damaged
    }
    match proto {
        tcp::TCP => tcp::input(srv, HDR + ihl, total - ihl),
        UDP => udp::input(srv, HDR + ihl, total - ihl, dst),
        ICMP => icmp(srv, HDR + ihl, total - ihl),
        _ => {}
    }
}

/// The sum of the pseudo-header of a UDP datagram or TCP segment of
/// protocol `proto`, `len` octets long, between addresses `a` and `b`,
/// for `Frame::sum` to start from (the assembly server's ip_pseudo).
pub fn pseudo(a: u32, b: u32, proto: u32, len: usize) -> u32 {
    (a >> 16) + (a & 0xffff) + (b >> 16) + (b & 0xffff) + proto + len as u32
}

/// The ICMP message at `at` in `Frame::RECV`, `n` octets long: answer an
/// echo request, and take the reply the ping waits for.
fn icmp(srv: &mut Server, at: usize, n: usize) {
    let f = Frame::RECV;
    if n < CDATA || f.sum(at, n, 0) != 0 {
        return;
    }
    let src = f.get_n(ISRC, 4); // who sent it
    match f.get(at + CTYPE) {
        ECHO_REQUEST => pong(srv, at, n, src),
        ECHO_REPLY => echoed(srv, at, src),
        _ => {}
    }
}

/// Answer the echo request at `at`, `n` octets long, from `src` with the
/// same message as an echo reply, back where it came from.
fn pong(srv: &mut Server, at: usize, n: usize, src: u32) {
    let to = Frame::RECV.get_mac(SRC);
    let f = Frame::SEND;
    f.copy(IHDR, Frame::RECV, at, n);
    f.put(IHDR + CTYPE, ECHO_REPLY);
    f.put_n(IHDR + CCSUM, 0, 2);
    let sum = f.sum(IHDR, n, 0);
    f.put_n(IHDR + CCSUM, sum as u32, 2);
    let _ = send(srv, to, src, ICMP, n);
}

/// An echo reply at `at` from `src`: the ping's, if it waits for it and
/// the identifier and sequence number are its own.
fn echoed(srv: &mut Server, at: usize, src: u32) {
    let Some(p) = srv.ping else { return };
    let f = Frame::RECV;
    if p.arp || p.target != src {
        return;
    }
    if f.get_n(at + CID, 2) as i64 != p.pid || f.get_n(at + CSEQ, 2) != p.seq {
        return;
    }
    // The rounds it took, from the low words, as the machine's sub gives
    // them: plus 3^27 when the low word wrapped since the request went.
    let mut took = Time::now().low - p.start;
    if took < -(TIMEH_TICKS / 2) {
        took += TIMEH_TICKS;
    }
    done(srv, took);
}

/// IP_PING: ping(address `a[0]`, seq `a[1]`, wait `a[2]`) for process
/// `pid`. The answer now, or None while the ping is under way.
pub fn ping(srv: &mut Server, pid: i64, a: [i64; 3]) -> Option<i64> {
    if srv.ping.is_some() {
        return Some(E_BUSY);
    }
    let [target, seq, wait] = a;
    if target <= 0 || target >= LIMIT || !(0..=65535).contains(&seq) || wait <= 0 {
        return Some(E_INVAL);
    }
    let Some(hop) = route(srv, target as u32) else {
        return Some(E_NOROUTE);
    };
    let dead = Time::later(wait);
    srv.ping = Some(Ping { pid, target: target as u32, seq: seq as u32, hop, arp: false, start: 0, dead });
    srv.rearm();
    match arp::resolve(srv, hop) {
        Some(mac) => echo(srv, mac),
        None => {
            if let Some(p) = &mut srv.ping {
                p.arp = true;
            }
            if let Err(e) = arp::ask(srv, hop) {
                done(srv, e);
            }
        }
    }
    None
}

/// Before each receive: if the ping waits for its hop's Ethernet address
/// and ARP has told it, send the request now.
pub fn ready(srv: &mut Server) {
    if let Some(p) = srv.ping
        && p.arp
        && let Some(mac) = arp::resolve(srv, p.hop)
    {
        echo(srv, mac);
    }
}

/// Send the ping's echo request to its hop at `to`, and wait for the
/// reply.
fn echo(srv: &mut Server, to: Mac) {
    let Some(p) = &mut srv.ping else { return };
    let f = Frame::SEND;
    let m = IHDR; // the ICMP message
    f.put(m + CTYPE, ECHO_REQUEST);
    f.put(m + CTYPE + 1, 0); // its code
    f.put_n(m + CCSUM, 0, 2);
    f.put_n(m + CID, p.pid as u32, 2); // the identifier: the caller
    f.put_n(m + CSEQ, p.seq, 2);
    for i in 0..DATA {
        f.put(m + CDATA + i, i as u32);
    }
    let sum = f.sum(m, CDATA + DATA, 0);
    f.put_n(m + CCSUM, sum as u32, 2);
    p.arp = false;
    let target = p.target;
    head(srv, to, target, ICMP, CDATA + DATA);
    if let Some(p) = &mut srv.ping {
        p.start = Time::now().low;
    }
    if let Err(e) = frame::send(srv.net, IHDR + CDATA + DATA) {
        done(srv, e);
    }
}

/// Answer the ping with `r`, and forget it.
pub fn done(srv: &mut Server, r: i64) {
    if let Some(p) = srv.ping {
        sys::reply(p.pid, [r, 0, 0, 0]);
    }
    forget(srv);
}

/// Forget the ping, answered or with nobody to answer now.
pub fn forget(srv: &mut Server) {
    srv.ping = None;
    srv.rearm();
}
