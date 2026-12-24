// UDP: a process binds one port (IP_BIND), sends from it (IP_SEND) and
// receives what comes to it (IP_RECEIVE), as the Rust server's udp.rs did,
// and the assembly server's ip_bind, ip_usend, ip_urecv, ip_udp, ip_keep,
// ip_uecho and ip_uout before it.
//
// A datagram for a process with no receive waiting is kept in one of
// SLOTS slots in window 2 and given to its next receive, oldest first;
// one that finds no free slot is dropped, as UDP allows, and so is one
// carrying more than DATAGRAM_MAX, never cut short. A datagram to port 7
// that no process has bound is sent straight back: the echo service. A
// send to a host whose Ethernet address is not known waits for ARP; one
// such send waits at a time. A datagram to 255.255.255.255 goes to every
// host on the wire, with no ARP, and one to 255.255.255.255 comes to its
// port as if to our own address, as DHCP needs (sbin/dhcp).
//
// A client's datagram, both ways, is the other end's address and port (4
// and 2 octets), then the data.
//
// The table of ports, held receives and kept datagrams, and the send that
// waits for ARP, is ports.tst's, which needs no kernel and so has tests
// of its own (tests.tst); this module does the copies, replies and frames
// around it. The Rust's Udp held its table of NPROC entries through a
// `&'static mut` into the heap, which Tryst cannot store: the table is a
// field of Udp, in the server's record in the heap (lib.tst), and `init`
// writes it in place, since the heap's zeros are no Tryst `false` and a
// Udp made on the stack and copied would not fit it.
//
// As every module here: what the Rust held as B32 is octets::u32::U32,
// a usize is a Word, and a function on the server takes `inout srv:
// Server`.

mod ports;

use Server;
use Time;
use index;
use NP;
use arp;
use ip;
use sys;
use frame::Frame;
use frame::Mac;
use frame::SRC;
use frame::field;
use ip::IHDR;
use ip::ISRC;
use ip::UDP;
use layout::DATAGRAM_MAX;
use layout::E_BUSY;
use layout::E_FAULT;
use layout::E_INVAL;
use layout::E_NOROUTE;
use layout::E_TIMEDOUT;
use layout::PAGE;
use octets::u32::U32;
use udp::ports::Ports;
use udp::ports::SLOTS;
use udp::ports::Waiting;

// A UDP header, from its start, and the data after it.
const SPORT: Word = 0;
const DPORT: Word = 2;
const ULEN: Word = 4;
const UCSUM: Word = 6;
const UDATA: Word = 8;
// What a client's datagram has before its data: an address and a port.
const PEER: Word = 6;
// Where Frame::send() holds a client's datagram, so that its data is
// where the UDP header's data goes.
const CLIENT: Word = IHDR + UDATA - PEER;
// The most a client's datagram holds.
const MOST: Word = DATAGRAM_MAX + PEER;

// Datagrams kept for later receives, each in SLOT trytes of window 2,
// from its first tryte, so that each starts a word.
const SLOT: Word = 1602;

// A sum of 0 sent as its other form, all ones: 0 says there is none.
const NO_SUM: Word = 0xffff;

pub struct Udp {
    ports: Ports[Time],
}

impl Udp {
    // Every process with no port, no receive waiting and nothing kept,
    // and no send waiting for ARP, written in place in the server's
    // record. Tryst has no assertion at compile time, so the layout's three
    // facts, which the Rust asserted as it built, are checked here, once,
    // before the server serves: a slot holds a datagram from a word,
    // window 2 holds every slot, and Frame::send() a client's datagram.
    pub fn init(inout self) {
        assert(SLOT % 3 == 0 && MOST <= SLOT);
        assert(SLOTS * SLOT <= PAGE);
        assert(CLIENT + MOST <= PAGE);
        self.ports.init();
    }

    // The earliest time anything here waits for: the send's ARP wait and
    // each receive's time limit.
    pub fn earliest(self) -> Option[Time] {
        self.ports.earliest()
    }
}

// IP_BIND: bind(port) for process `pid`: give it `port`, or with 0 a free
// one, in place of any it had.
pub fn bind(inout srv: Server, pid: Word, port: Word) -> Word {
    let me = match index(pid) {
        Some(p) => p,
        None => return E_INVAL,
    };
    srv.udp.ports.bind(inout srv.ephem, me, port)
}

// IP_SEND: send(buffer a[0], n a[1]) for process `pid`: the answer now,
// or None while it waits for ARP.
pub fn send(inout srv: Server, pid: Word, a: [Word; 3]) -> Option[Word] {
    let buf = a[0];
    let n = a[1];
    let me = match index(pid) {
        Some(p) => p,
        None => return Some(E_INVAL),
    };
    let port = srv.udp.ports.port(me);
    if n < PEER || n > MOST || port == field(0) {
        return Some(E_INVAL); // n out of range, or no port to send from
    }
    if copyin(me, buf, n) != 0 {
        return Some(E_FAULT);
    }
    // The address the client gave, as trytes: one of 32 bits, not 0.
    let dst = match U32::new(address()) {
        Some(d) => d,
        None => return Some(E_INVAL),
    };
    if dst == field(0) {
        return Some(E_INVAL);
    }
    if dst == ip::everyone() {
        return Some(out(inout srv, Mac::broadcast(), port, n)); // no hop to ask ARP for
    }
    let hop = match ip::route(srv, dst) {
        Some(h) => h,
        None => return Some(E_NOROUTE),
    };
    if let Some(mac) = arp::resolve(srv, hop) {
        return Some(out(inout srv, mac, port, n));
    }
    if srv.udp.ports.sending().is_some() {
        return Some(E_BUSY); // one may wait for ARP
    }
    if let Err(e) = arp::ask(inout srv, hop) {
        return Some(e);
    }
    let w = Waiting { pid: me, buf: buf, n: n, hop: hop, dead: Time::later(arp::WAIT) };
    srv.udp.ports.wait_send(Some(w));
    srv.rearm();
    None
}

// Before each receive: if the send waiting for ARP has its answer, send
// it now, from the caller's buffer again, as Frame::send() has been used
// since.
pub fn ready(inout srv: Server) {
    let w = match srv.udp.ports.sending() {
        Some(w) => w,
        None => return,
    };
    let mac = match arp::resolve(srv, w.hop) {
        Some(m) => m,
        None => return,
    };
    srv.udp.ports.wait_send(None);
    let r = if copyin(w.pid, w.buf, w.n) != 0 {
        E_FAULT
    } else {
        let port = srv.udp.ports.port(w.pid);
        out(inout srv, mac, port, w.n)
    };
    srv.rearm();
    sys::reply(w.pid, [r, 0, 0, 0]);
}

// Copy process `p`'s datagram at `buf`, `n` octets, to Frame::send()'s
// CLIENT: 0, or how it failed.
fn copyin(p: Word, buf: Word, n: Word) -> Word {
    sys::copyin(p, buf, Frame::send().piece(CLIENT, n))
}

// The address of the client's datagram at Frame::send()'s CLIENT, as the
// client gave it: trytes, read as the assembly server read them
// (tget_n), not octets.
fn address() -> Word {
    Frame::send().tget_n(CLIENT, 4)
}

// Send the client's datagram at Frame::send()'s CLIENT, `n` octets, from
// port `sport` to Ethernet address `to`: 0, or what the send said when it
// failed. The address is the one `send` checked, read again, modulo 2^32
// as the assembly server cut it (the client's buffer, read again after
// ARP, may hold another); the port is not checked, and goes out as the
// assembly server's ip_uout wrote it (tput_n).
fn out(inout srv: Server, to: Mac, sport: U32, n: Word) -> Word {
    let f = Frame::send();
    let dst = U32::wrap(address()); // read before the header covers them
    // Two trytes: |dport| < 2^22, written back as the signed value it is.
    let dport = U32::wrap(f.tget_n(CLIENT + 4, 2));
    let len = n - PEER + UDATA; // the UDP length: n is PEER or more
    f.put_n(IHDR + SPORT, sport, 2);
    f.tput_n(IHDR + DPORT, dport, 2);
    f.put_n(IHDR + ULEN, field(len), 2);
    f.put_n(IHDR + UCSUM, field(0), 2);
    let sum = f.sum(IHDR, len, ip::pseudo(srv.addr, dst, UDP, len));
    let sum = if sum == field(0) { field(NO_SUM) } else { sum }; // 0 would say there is none
    f.put_n(IHDR + UCSUM, sum, 2);
    match ip::send(inout srv, to, dst, UDP, len) {
        Ok(_) => 0,
        Err(e) => e,
    }
}

// IP_RECEIVE: receive(buffer a[0], size a[1], wait a[2]) for process
// `pid`: the answer now, or None while it waits.
pub fn receive(inout srv: Server, pid: Word, a: [Word; 3]) -> Option[Word] {
    let buf = a[0];
    let size = a[1];
    let wait = a[2];
    let me = match index(pid) {
        Some(p) => p,
        None => return Some(E_INVAL),
    };
    // Room for any datagram, so that none is too long to give.
    if srv.udp.ports.port(me) == field(0) || size < MOST || wait < 0 {
        return Some(E_INVAL);
    }
    if let Some(k) = srv.udp.ports.oldest(me) {
        let len = srv.udp.ports.kept(k);
        if sys::copyout(pid, Frame::kept().piece(k * SLOT, len), buf) != 0 {
            return Some(E_FAULT); // not given: kept for the next receive
        }
        srv.udp.ports.given(k);
        return Some(len);
    }
    let dead: Option[Time] = if wait == 0 { None } else { Some(Time::later(wait)) };
    srv.udp.ports.hold(me, buf, dead);
    srv.rearm();
    None
}

// The frame received holds a UDP datagram of `n` octets at `at`, after
// the IP header, sent to `dst` (ours, or everyone): give it to the
// receive waiting on its port, or keep it for the next; to port 7 with
// nobody on it, send it back.
pub fn input(inout srv: Server, at: Word, n: Word, dst: U32) {
    let f = Frame::recv();
    if n < UDATA {
        return;
    }
    let len = f.get_n(at + ULEN, 2).word(); // the UDP length
    // Past DATAGRAM_MAX it is dropped, never cut short.
    if len < UDATA || len > n || len > UDATA + DATAGRAM_MAX {
        return;
    }
    let src = f.get_n(ISRC, 4); // who sent it
    if f.get_n(at + UCSUM, 2) != field(0) && f.sum(at, len, ip::pseudo(src, dst, UDP, len)) != field(0) {
        return; // damaged; a checksum of 0 says it was sent without one
    }
    let dport = f.get_n(at + DPORT, 2);
    let sport = f.get_n(at + SPORT, 2);
    // As a client sees it: the sender's address and port, then the data.
    let d = at + UDATA - PEER;
    f.put_n(d, src, 4);
    f.put_n(d + 4, sport, 2);
    let len = len - UDATA + PEER;
    match srv.udp.ports.owner(dport) {
        Some(p) => deliver(inout srv, p, d, len),
        None => echo(inout srv, d, len, dport, dst),
    }
}

// Give process `p` the client's datagram at `d` in Frame::recv(), `len`
// octets, if a receive waits; keep it if none does, or if the copy fails.
fn deliver(inout srv: Server, p: Word, d: Word, len: Word) {
    if let Some(r) = srv.udp.ports.take(p) {
        let given = sys::copyout(p, Frame::recv().piece(d, len), r.buf) == 0;
        let answer = if given { len } else { E_FAULT };
        sys::reply(p, [answer, 0, 0, 0]);
        srv.rearm(); // its time limit is gone
        if given {
            return;
        }
    }
    keep(inout srv.udp, p, d, len);
}

// Keep the client's datagram at `d` in Frame::recv(), `len` octets, for
// process `p`'s next receive, in a free slot; with none free it is
// dropped.
fn keep(inout u: Udp, p: Word, d: Word, len: Word) {
    if let Some(k) = u.ports.keep(p, len) {
        Frame::kept().copy(k * SLOT, Frame::recv(), d, len);
    }
}

// The echo service: send the client's datagram at `d` in Frame::recv(),
// `len` octets, for `port`, back where it came from, if `port` is 7 and
// it came to our own address, not to everyone: no storms.
fn echo(inout srv: Server, d: Word, len: Word, port: U32, dst: U32) {
    if port != field(ECHO) || dst != srv.addr {
        return;
    }
    Frame::send().copy(CLIENT, Frame::recv(), d, len);
    let to = Frame::recv().get_mac(SRC);
    out(inout srv, to, field(ECHO), len);
}

// The alarm: fail each receive whose time is up at `now`.
pub fn expire(inout srv: Server, now: Time) {
    if !srv.udp.ports.holding() {
        return; // no receive waits: no need to look
    }
    for p in 0..NP {
        if srv.udp.ports.due(p, now) {
            sys::reply(p, [E_TIMEDOUT, 0, 0, 0]);
        }
    }
}

// The alarm: fail the send waiting for ARP if its time is up at `now`:
// ARP never answered.
pub fn expire_send(inout srv: Server, now: Time) {
    if let Some(w) = srv.udp.ports.send_due(now) {
        sys::reply(w.pid, [E_TIMEDOUT, 0, 0, 0]);
    }
}

// Process `pid` has ended: its port, receive, kept datagrams and any send
// waiting for ARP go with it.
pub fn ended(inout srv: Server, pid: Word) {
    if let Some(p) = index(pid) {
        srv.udp.ports.ended(p);
    }
}

// What the other modules take of this one (ip.tst and tcp.tst are written
// against these signatures). The ports and their search are ports.tst's,
// given here under the names the Rust's udp.rs gave them.

// The echo service's port, UDP's and TCP's; bind(0) and a connect choose
// a port from EPHEMERAL up, below PORTS.
pub const ECHO: Word = 7;
pub const EPHEMERAL: Word = ports::EPHEMERAL;
pub const PORTS: Word = ports::PORTS;
// How many ports a search from EPHEMERAL has to try.
pub const EPHEMERALS: Word = ports::EPHEMERALS;

// The port the search tries after `p`: on up, below PORTS, and round to
// EPHEMERAL again.
pub fn next_port(p: U32) -> U32 {
    ports::next_port(p)
}
