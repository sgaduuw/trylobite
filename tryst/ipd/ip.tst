// IPv4 and ICMP: the checks a packet passes before it is looked at, the
// header of one sent, routing, and ICMP echo both ways: the server
// answers pings, and IP_PING sends one for a client, one at a time, as
// the assembly server's ip_ipv4, ip_pong, ip_ping, ip_echo, ip_iphead
// and ip_route did. The Rust server's ip.rs in Tryst.
//
// The header's offsets and the arithmetic that needs no server (the hop,
// the identification, the pseudo-header, the header head() writes) are
// ipv4.tst's, so that tests.tst can reach them; the pub offsets other
// modules read are named here as well, from there.
//
// As every module here: what the Rust held as B32 is octets::u32::U32,
// a usize is a Word, a u8 field value is a Word, and a function on the
// server takes `inout srv: Server`.

mod ipv4;

use Server;
use Time;
use arp;
use frame;
use frame::Frame;
use frame::HDR;
use frame::Mac;
use frame::SRC;
use frame::field;
use ip::ipv4::CSUM;
use ip::ipv4::IDST;
use ip::ipv4::LOW16;
use ip::ipv4::PROTO;
use ip::ipv4::TOTAL;
use ip::ipv4::VHL;
use layout::E_BUSY;
use layout::E_INVAL;
use layout::E_NOROUTE;
use octets::u32::U32;
use sys;
use tcp;
use udp;

pub const ISRC: Word = ipv4::ISRC; // the source address in a frame
pub const IHDR: Word = ipv4::IHDR; // where what IP carries starts

// The protocols, one octet: ICMP, and UDP, the one a packet to everyone
// may carry.
const ICMP: Word = 1;
pub const UDP: Word = 17;

// An ICMP message, from its start: its type (8 an echo request, 0 its
// reply) and code, checksum, identifier, sequence number and data.
const CTYPE: Word = 0;
const CCSUM: Word = 2;
const CID: Word = 4;
const CSEQ: Word = 6;
const CDATA: Word = 8;
const ECHO_REQUEST: Word = 8;
const ECHO_REPLY: Word = 0;
// Octets of data a ping carries: 0, 1, 2, ...
const DATA: Word = 56;

// 255.255.255.255, every host on the network. A function, since a
// struct is no constant.
pub fn everyone() -> U32 {
    U32::wrap(4294967295)
}

// The ping under way: the client that asked, the address, sequence
// number and hop, whether it waits for the hop's Ethernet address (else
// for the echo reply), when the request went (the clock's low word) and
// when it runs out of time.
#[derive(Copy, Clone)]
pub struct Ping {
    pub pid: Word,
    target: U32,
    seq: U32,
    hop: U32,
    arp: bool,
    start: Word,
    pub dead: Time,
}

// The next hop toward `addr`: itself on our network, else the gateway;
// None with no way there (ipv4.tst's hop).
pub fn route(srv: Server, addr: U32) -> Option[U32] {
    ipv4::hop(addr, srv.addr, srv.prefix, srv.gateway)
}

// Write `Frame::send()`'s Ethernet and IPv4 headers, without options: a
// packet to `dst` at Ethernet address `to`, of protocol `proto`, carrying
// the `len` octets that follow the header. ipv4::header lays them out in
// a buffer here, which a test can read, and they go to the frame an octet
// at a time, since a Frame's window takes nothing larger from outside it.
fn head(inout srv: Server, to: Mac, dst: U32, proto: Word, len: Word) {
    let mut o: [Tryte; IHDR] = [0; IHDR];
    ipv4::header(inout o[..], to, srv.mac, srv.addr, dst, srv.ident, proto, len);
    srv.ident = ipv4::next_ident(srv.ident);
    let f = Frame::send();
    for i in 0..IHDR {
        f.put(i, o[i] as Word);
    }
}

// Send the `len` octets at IHDR in the frame being sent, as protocol
// `proto`, to `dst` by Ethernet address `to`: what the send said when it
// failed.
pub fn send(inout srv: Server, to: Mac, dst: U32, proto: Word, len: Word) -> Result[(), Word] {
    head(inout srv, to, dst, proto, len);
    frame::send(IHDR + len)
}

// The frame received, of `len` octets, is IPv4, HDR of them at least.
// Only ICMP, UDP and TCP to our own address are for us, and UDP to
// everyone; a packet longer than its frame, or with a header shorter than
// one or longer than the packet, or damaged, is dropped.
pub fn input(inout srv: Server, len: Word) {
    let f = Frame::recv();
    if len < IHDR {
        return;
    }
    let vhl = f.get(VHL);
    if builtin::bsh(vhl, -4) != 4 {
        return;
    }
    let ihl = builtin::band(vhl, 15) * 4; // the header's length
    if ihl < IHDR - HDR {
        return;
    }
    // The packet's length: at least its header, at most what the frame
    // holds past the Ethernet header, so HDR + ihl and HDR + total are
    // within len.
    let total = f.get_n(TOTAL, 2).word();
    if total < ihl || total > len - HDR {
        return;
    }
    let dst = f.get_n(IDST, 4);
    let proto = f.get(PROTO);
    if dst != srv.addr && (dst != everyone() || proto != UDP) {
        return;
    }
    if f.sum(HDR, ihl, field(0)) != field(0) {
        return; // damaged
    }
    // A constant is no pattern (a name in one binds): compared in turn.
    if proto == tcp::TCP {
        tcp::input(inout srv, HDR + ihl, total - ihl);
    } else if proto == UDP {
        udp::input(inout srv, HDR + ihl, total - ihl, dst);
    } else if proto == ICMP {
        icmp(inout srv, HDR + ihl, total - ihl);
    }
}

// The pseudo-header's sum, the start of a UDP or TCP checksum (ipv4.tst
// says how).
pub fn pseudo(a: U32, b: U32, proto: Word, len: Word) -> U32 {
    ipv4::pseudo(a, b, proto, len)
}

// The ICMP message at `at` in `Frame::recv()`, `n` octets long: answer an
// echo request, and take the reply the ping waits for.
fn icmp(inout srv: Server, at: Word, n: Word) {
    let f = Frame::recv();
    if n < CDATA || f.sum(at, n, field(0)) != field(0) {
        return;
    }
    let src = f.get_n(ISRC, 4); // who sent it
    let kind = f.get(at + CTYPE);
    if kind == ECHO_REQUEST {
        pong(inout srv, at, n, src);
    } else if kind == ECHO_REPLY {
        echoed(inout srv, at, src);
    }
}

// Answer the echo request at `at`, `n` octets long, from `src` with the
// same message as an echo reply, back where it came from.
fn pong(inout srv: Server, at: Word, n: Word, src: U32) {
    let to = Frame::recv().get_mac(SRC);
    let f = Frame::send();
    f.copy(IHDR, Frame::recv(), at, n);
    f.put(IHDR + CTYPE, ECHO_REPLY);
    f.put_n(IHDR + CCSUM, field(0), 2);
    let sum = f.sum(IHDR, n, field(0));
    f.put_n(IHDR + CCSUM, sum, 2);
    // A reply that fails to leave is the pinger's to ask again.
    let _ = send(inout srv, to, src, ICMP, n);
}

// An echo reply at `at` from `src`: the ping's, if it waits for it and
// the identifier and sequence number are its own.
fn echoed(inout srv: Server, at: Word, src: U32) {
    let p = match srv.ping {
        Some(p) => p,
        None => return,
    };
    let f = Frame::recv();
    if p.arp || p.target != src {
        return;
    }
    if f.get_n(at + CID, 2).word() != p.pid || f.get_n(at + CSEQ, 2) != p.seq {
        return;
    }
    // The rounds it took, from the low words, as the machine's sub gives
    // them: plus 3^27 when the low word wrapped since the request went.
    done(inout srv, Time::now().low.wrapping_sub(p.start));
}

// IP_PING: ping(address a[0], seq a[1], wait a[2]) for process `pid`:
// the answer now, or None while it is under way.
pub fn ping(inout srv: Server, pid: Word, a: [Word; 3]) -> Option[Word] {
    if srv.ping.is_some() {
        return Some(E_BUSY);
    }
    // An address of 32 bits but 0, a sequence number of 16 and a wait of
    // more than 0 ticks.
    let target = match U32::new(a[0]) {
        Some(t) => t,
        None => return Some(E_INVAL),
    };
    let seq = match U32::new(a[1]) {
        Some(s) => s,
        None => return Some(E_INVAL),
    };
    let wait = a[2];
    if target == field(0) || seq.word() > LOW16 || wait <= 0 {
        return Some(E_INVAL);
    }
    let hop = match route(srv, target) {
        Some(h) => h,
        None => return Some(E_NOROUTE),
    };
    let dead = Time::later(wait);
    srv.ping = Some(Ping {
        pid: pid,
        target: target,
        seq: seq,
        hop: hop,
        arp: false,
        start: 0,
        dead: dead,
    });
    srv.rearm();
    match arp::resolve(srv, hop) {
        Some(mac) => echo(inout srv, mac),
        None => {
            match srv.ping {
                Some(p) => p.arp = true,
                None => {}
            }
            if let Err(e) = arp::ask(inout srv, hop) {
                done(inout srv, e);
            }
        }
    }
    None
}

// Before each receive: if the ping waits for its hop's Ethernet address
// and ARP has told it, send the request now.
pub fn ready(inout srv: Server) {
    let p = match srv.ping {
        Some(p) => p,
        None => return,
    };
    if !p.arp {
        return;
    }
    if let Some(mac) = arp::resolve(srv, p.hop) {
        echo(inout srv, mac);
    }
}

// Send the ping's echo request to its hop at `to`, and wait for the
// reply.
fn echo(inout srv: Server, to: Mac) {
    let p = match srv.ping {
        Some(p) => p,
        None => return,
    };
    let f = Frame::send();
    let m = IHDR; // the ICMP message
    f.put(m + CTYPE, ECHO_REQUEST);
    f.put(m + CTYPE + 1, 0); // its code
    f.put_n(m + CCSUM, field(0), 2);
    // The identifier: the caller, whose number is below NPROC, so its low
    // 16 bits are all of it.
    f.put_n(m + CID, U32::wrap(p.pid), 2);
    f.put_n(m + CSEQ, p.seq, 2);
    for i in 0..DATA {
        f.put(m + CDATA + i, i); // below DATA, 56: an octet
    }
    let sum = f.sum(m, CDATA + DATA, field(0));
    f.put_n(m + CCSUM, sum, 2);
    match srv.ping {
        Some(q) => q.arp = false,
        None => {}
    }
    head(inout srv, to, p.target, ICMP, CDATA + DATA);
    match srv.ping {
        Some(q) => q.start = Time::now().low,
        None => {}
    }
    if let Err(e) = frame::send(IHDR + CDATA + DATA) {
        done(inout srv, e);
    }
}

// Answer the ping under way with `r`, and forget it.
pub fn done(inout srv: Server, r: Word) {
    if let Some(p) = srv.ping {
        sys::reply(p.pid, [r, 0, 0, 0]);
    }
    forget(inout srv);
}

// Forget the ping under way, answered or with nobody to answer now.
pub fn forget(inout srv: Server) {
    srv.ping = None;
    srv.rearm();
}
