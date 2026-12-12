//! IPv4 and ICMP: the checks a packet passes before it is looked at, the
//! header of one sent, routing, and ICMP echo both ways: the server
//! answers pings, and IP_PING sends one for a client, one at a time, as
//! the assembly server's ip_ipv4, ip_pong, ip_ping, ip_echo, ip_iphead
//! and ip_route did.

use crate::frame::{self, DST, Frame, HDR, Mac, ONE, SRC, T_IP, TYPE, ZERO, field, octet};
use crate::layout::word::{E_BUSY, E_INVAL, E_NOROUTE};
use crate::{Server, Time, arp, sys, tcp, udp};
use trynum::{B32, Word};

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

/// The protocols, one octet: ICMP, and UDP, the one a packet to everyone
/// may carry.
const ICMP: u8 = 1;
pub const UDP: u8 = 17;
const TTL: u8 = 64;

/// 255.255.255.255, every host on the wire.
pub const EVERYONE: B32 = B32::from_u32(0xffff_ffff);
/// The low 16 bits: the identification counts modulo 2^16.
const LOW16: B32 = B32::from_u32(0xffff);

/// An ICMP message, from its start: its type (8 an echo request, 0 its
/// reply) and code, checksum, identifier, sequence number and data.
const CTYPE: usize = 0;
const CCSUM: usize = 2;
const CID: usize = 4;
const CSEQ: usize = 6;
const CDATA: usize = 8;
const ECHO_REQUEST: u8 = 8;
const ECHO_REPLY: u8 = 0;
/// Octets of data a ping carries: 0, 1, 2, ...
const DATA: usize = 56;

/// The ping under way: the client that asked, the address, sequence
/// number and hop, whether it waits for the hop's Ethernet address (else
/// for the echo reply), when the request went (the clock's low word) and
/// when it runs out of time.
#[derive(Clone, Copy)]
pub struct Ping {
    pub pid: Word,
    target: B32,
    seq: B32,
    hop: B32,
    arp: bool,
    start: Word,
    pub dead: Time,
}

/// The hop on the way to `addr`: itself if it is on our network, else
/// the gateway; None if there is none.
pub fn route(srv: &Server, addr: B32) -> Option<B32> {
    // The bits of the host part: prefix is 0 to 32 (config checks it), and
    // a shift of 32 leaves 0, so a prefix of 0 puts every address here.
    let host = 32 - srv.prefix;
    if addr.shr(host) == srv.addr.shr(host) {
        Some(addr)
    } else if srv.gateway != ZERO {
        Some(srv.gateway)
    } else {
        None
    }
}

/// Write `Frame::SEND`'s Ethernet and IPv4 headers, without options: a
/// packet to `dst` at Ethernet address `to`, of protocol `proto`, carrying
/// the `len` octets that follow the header.
fn head(srv: &mut Server, to: Mac, dst: B32, proto: u8, len: usize) {
    let f = Frame::SEND;
    f.put_mac(DST, to);
    f.put_mac(SRC, srv.mac);
    f.put_n(TYPE, T_IP, 2);
    f.put(VHL, 0x45); // version 4, five words long
    f.put(TOS, 0);
    f.put_n(TOTAL, field(IHDR - HDR + len), 2);
    f.put_n(IDENT, srv.ident, 2);
    srv.ident = srv.ident.wrapping_add(ONE) & LOW16;
    f.put_n(FRAG, ZERO, 2);
    f.put(TTLAT, TTL);
    f.put(PROTO, proto);
    f.put_n(CSUM, ZERO, 2);
    f.put_n(ISRC, srv.addr, 4);
    f.put_n(IDST, dst, 4);
    let sum = f.sum(HDR, IHDR - HDR, ZERO);
    f.put_n(CSUM, sum, 2);
}

/// Send what `Frame::SEND` holds from `IHDR`, `len` octets of protocol
/// `proto`, to `dst` at Ethernet address `to`: what the send said when it
/// failed.
pub fn send(srv: &mut Server, to: Mac, dst: B32, proto: u8, len: usize) -> Result<(), Word> {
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
    let ihl = usize::from(vhl & 15) * 4; // the header's length
    if ihl < IHDR - HDR {
        return;
    }
    // The packet's length: at least its header, at most what the frame
    // holds past the Ethernet header, so HDR + ihl and HDR + total are
    // within len.
    let total = f.get_n(TOTAL, 2).to_usize();
    if total < ihl || total > len - HDR {
        return;
    }
    let dst = f.get_n(IDST, 4);
    let proto = f.get(PROTO);
    if dst != srv.addr && (dst != EVERYONE || proto != UDP) {
        return;
    }
    if f.sum(HDR, ihl, ZERO) != ZERO {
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
pub fn pseudo(a: B32, b: B32, proto: u8, len: usize) -> B32 {
    // Six numbers below 2^16 and a length: no sum reaches 2^32.
    let halves = a.shr(16).wrapping_add(a & LOW16).wrapping_add(b.shr(16)).wrapping_add(b & LOW16);
    halves.wrapping_add(octet(proto)).wrapping_add(field(len))
}

/// The ICMP message at `at` in `Frame::RECV`, `n` octets long: answer an
/// echo request, and take the reply the ping waits for.
fn icmp(srv: &mut Server, at: usize, n: usize) {
    let f = Frame::RECV;
    if n < CDATA || f.sum(at, n, ZERO) != ZERO {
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
fn pong(srv: &mut Server, at: usize, n: usize, src: B32) {
    let to = Frame::RECV.get_mac(SRC);
    let f = Frame::SEND;
    f.copy(IHDR, Frame::RECV, at, n);
    f.put(IHDR + CTYPE, ECHO_REPLY);
    f.put_n(IHDR + CCSUM, ZERO, 2);
    let sum = f.sum(IHDR, n, ZERO);
    f.put_n(IHDR + CCSUM, sum, 2);
    let _ = send(srv, to, src, ICMP, n);
}

/// An echo reply at `at` from `src`: the ping's, if it waits for it and
/// the identifier and sequence number are its own.
fn echoed(srv: &mut Server, at: usize, src: B32) {
    let Some(p) = srv.ping else { return };
    let f = Frame::RECV;
    if p.arp || p.target != src {
        return;
    }
    if Word::from(f.get_n(at + CID, 2)) != p.pid || f.get_n(at + CSEQ, 2) != p.seq {
        return;
    }
    // The rounds it took, from the low words, as the machine's sub gives
    // them: plus 3^27 when the low word wrapped since the request went.
    done(srv, Time::now().low.wrapping_sub(p.start));
}

/// IP_PING: ping(address `a[0]`, seq `a[1]`, wait `a[2]`) for process
/// `pid`. The answer now, or None while the ping is under way.
pub fn ping(srv: &mut Server, pid: Word, a: [Word; 3]) -> Option<Word> {
    if srv.ping.is_some() {
        return Some(E_BUSY);
    }
    let [target, seq, wait] = a;
    // An address of 32 bits but 0, a sequence number of 16 and a wait of
    // more than 0 ticks.
    let (Some(target), Some(seq)) = (B32::from_word(target), B32::from_word(seq)) else {
        return Some(E_INVAL);
    };
    if target == ZERO || seq > LOW16 || wait <= Word::ZERO {
        return Some(E_INVAL);
    }
    let Some(hop) = route(srv, target) else {
        return Some(E_NOROUTE);
    };
    let dead = Time::later(wait);
    srv.ping = Some(Ping { pid, target, seq, hop, arp: false, start: Word::ZERO, dead });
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
    f.put_n(m + CCSUM, ZERO, 2);
    // The identifier: the caller, whose number is below NPROC, so its low
    // 16 bits are all of it.
    f.put_n(m + CID, B32::wrapping_from_word(p.pid), 2);
    f.put_n(m + CSEQ, p.seq, 2);
    for i in 0..DATA {
        f.put(m + CDATA + i, i as u8); // below DATA, 56: an octet
    }
    let sum = f.sum(m, CDATA + DATA, ZERO);
    f.put_n(m + CCSUM, sum, 2);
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
pub fn done(srv: &mut Server, r: Word) {
    if let Some(p) = srv.ping {
        sys::reply(p.pid, [r, Word::ZERO, Word::ZERO, Word::ZERO]);
    }
    forget(srv);
}

/// Forget the ping, answered or with nobody to answer now.
pub fn forget(srv: &mut Server) {
    srv.ping = None;
    srv.rearm();
}
