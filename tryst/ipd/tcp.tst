// TCP, as the assembly server's ip_connect, ip_listen, ip_tserve,
// ip_ttimers, ip_tcp, ip_tseg, ip_tpush and ip_tsend did it: tcp.rs in
// Tryst (#385).
//
// A connection is an entry in a table of `NTCP`; its number is the
// handle its descriptor names (reserved before the work and filled last,
// SYS_RESERVE and SYS_FILL). IP_CONNECT makes one, IP_LISTEN and
// IP_ACCEPT take them, and IO_READ, IO_WRITE, IO_SHUTDOWN and IO_TIMEOUT
// reach it through the descriptor; its last descriptor closing
// (NOTE_CLOSED) closes it. A connection to port 7 that nobody listens
// on is the echo service.
//
// Each listener has a limit (IP_LISTEN): the most entries its port may
// hold at once, waiting to be accepted, accepted or closing (`count`;
// not the echo service's, nor outgoing ones, which may share a port
// with a listener). A SYN past it is dropped, never reset, and the
// client sends it again, as when no entry is free. The limit is also a
// reservation: what a listener does not use of it is held back
// (`reserved`), so an outgoing connection, or a SYN to the echo
// service, takes an entry only while more are free than are held back;
// otherwise the connect is E_NOSPC and the SYN is dropped. A listener's
// own SYN may take what it holds back and what nobody does, never what
// another listener holds back: entries counted to no listener (a
// thread's accepted ones once it listens on another port, the
// unaccepted ones of one that stopped, a stopped service's closing
// ones) can leave fewer free than are held back. The limits together
// leave `UNRESERVED` entries that no reservation covers. Counting walks
// the table on each SYN and connect: no running counts to keep in step.
//
// Each connection holds `TBUF` octets to send, from the oldest not yet
// acknowledged, and as many received and not yet read, in two buffers
// from the heap, each a ring: what is taken from its front moves its
// start on, and nothing is moved. An entry takes its pair the first time
// it opens a connection and keeps it for the next it opens (entries are
// taken lowest first, so the free entries are the free list): the heap
// grows to the most connections open at once, and no further. Entry 0's
// pair is taken at startup, so that one connection opens however short
// memory has run since; another that finds the heap cannot grow is
// refused as one that finds no entry free.
//
// Segments carry up to `MSS` octets, a page-sized frame's, or what the
// other end's MSS says. Windows scale (RFC 7323) when both SYNs say so:
// ours counts `1 << WSCALE` octets, the other end's what its SYN said,
// and neither a SYN's own window. The window slides: as many segments go
// as the other end's window takes, and what is acknowledged makes room
// for more. Without an acknowledgement for the oldest octet out for its
// RTO, everything from it is sent again (go-back-N, as received segments
// out of order are dropped), and the RTO doubles. The RTO comes from
// measured round trips, as RFC 6298 has it: one segment at a time is
// timed, never one sent again (Karn's rule). Sequence numbers are
// modulo 2^32. There is no TIME-WAIT: a connection is forgotten once
// both FINs are acknowledged and its descriptor has closed. One whose
// descriptor has closed and whose other end keeps that from happening is
// reset (`tcb::outstayed`).
//
// Calls wait as held calls, one per calling thread (held.tst, by the
// thread's number): a read, a write or an accept; a listener and its
// accepts belong to the thread that listened. A read or write on a
// connection with a time limit (IO_TIMEOUT) answers E_TIMEDOUT when it
// waits that long, a write with how much went in if some did. A connect
// waits in its connection (the Tcb's `cpid`). `serve`, before each
// receive, moves what it can for each and answers those that are done.
//
// Every move of a connection's octets goes through `frame::copy`, or the
// kernel's copies to and from a client, a piece at a time: a ring's
// octets are at most two pieces, up to its end and on from its start.
//
// What a connection is, and what a segment, a timer or the window does
// to it with nothing sent, is tcb.tst, the module tcp::tcb, which needs
// no kernel and so is tested in tests.tst: its time to send again is the
// server's Time here, and the clock comes in as sys::time and
// Time::later. The Rust's Tcp held its tables (the NTCP Tcbs, and each
// process's port, limit and held call) through `&'static mut`s into the
// heap, which Tryst cannot store: they are fields of Tcp (and of Calls
// in it), arrays in the server's record in the heap (lib.tst), and
// `init` writes them in place.
//
// As every module here: what the Rust held as B32 is octets::u32::U32,
// a usize or a u8 is a Word, and a function on the server takes `inout
// srv: Server`. The flags are binary, tested with builtin::band; they
// are distinct bits, so a sum of them is their union. Sequence numbers
// are compared only as distances after wrapping_sub, as the Rust did.

pub mod tcb;

use frame::Frame;
use frame::Mac;
use frame::Piece;
use frame::Ring;
use frame::SRC;
use frame::TBUF;
use frame::field;
use held::calls::Calls;
use held::calls::Held;
use ip::ipv4::IHDR;
use ip::ipv4::ISRC;
use layout::E_BADF;
use layout::E_BUSY;
use layout::E_INVAL;
use layout::E_NOROUTE;
use layout::E_NOSPC;
use layout::E_PIPE;
use layout::E_REFUSED;
use layout::E_RESET;
use layout::E_TIMEDOUT;
use layout::IO_SHUTDOWN;
use layout::IO_TIMEOUT;
use layout::IO_WRITE;
use layout::LISTEN_DEFAULT;
use layout::NPROC;
use layout::NTCP;
use layout::UNRESERVED;
use octets::u32::U32;
use tcp::tcb::Head;
use tcp::tcb::MSS;
use tcp::tcb::State;
use tcp::tcb::TCPHDR;
use tcp::tcb::Tcb;
use tcp::tcb::WSCALE;
use tcp::tcb::acked;
use tcp::tcb::back_off;
use tcp::tcb::die;
use tcp::tcb::echo;
use tcp::tcb::next_segment;
use tcp::tcb::outstayed;
use tcp::tcb::rewind;
use tcp::tcb::ttime;
use udp::ECHO;
use udp::ports::EPHEMERALS;
use udp::ports::PORTS;
use udp::ports::next_port;
use Server;
use Time;
use time::earliest;
use index;
use arp;
use frame;
use held;
use ip;
use sys;
use tx;

// A segment, when the other end does not say.
const MSS_DEFAULT: Word = 536;
// How many times a segment is sent again before giving up.
const TRIES: Word = 6;
// Ticks a closed connection waits for the other end's FIN.
const LINGER: Word = 600000;

// A TCP header, from its start.
const SPORT: Word = 0;
const DPORT: Word = 2;
const SEQ: Word = 4;
const ACK: Word = 8;
const OFF: Word = 12; // its length in words, times 16
const FLAGS: Word = 13;
const WND: Word = 14;
const CSUM: Word = 16;
const URG: Word = 18;

// The flags, as the header's octet 13 holds them.
const F_FIN: Word = 1;
const F_SYN: Word = 2;
const F_RST: Word = 4;
const F_PSH: Word = 8;
const F_ACK: Word = 16;

pub struct Tcp {
    pub tcbs: [Tcb[Time]; NTCP],
    ports: [U32; NPROC],  // each process's listening port, 0 for none,
    limits: [Word; NPROC], // and the most connections it may hold, 0 for none
    pub calls: Calls[Time],
    // One past the last entry that may be in use: every one from here up
    // is Free. alloc raises it and `lower` brings it down, so that the
    // walks before each receive (serve, earliest, timers) pass over only
    // the entries in use, as the held-call walks go through only the
    // callers holding one (Calls.pids).
    pub top: Word,
}

impl Tcp {
    // Every port and limit 0, every call none and every entry free, entry
    // 0 with the rings `first`: written in place in the server's record.
    pub fn init(inout self, first: Ring) {
        for p in 0..NPROC {
            self.ports[p] = field(0);
            self.limits[p] = 0;
        }
        self.calls.init();
        for k in 0..NTCP {
            self.tcbs[k] = Tcb::free();
        }
        self.tcbs[0].buf = Some(first);
        self.top = 0;
    }

    // Bring `top` down past the Free entries at the end.
    pub fn lower(inout self) {
        while self.top > 0 && self.tcbs[self.top - 1].state == State::Free {
            self.top -= 1;
        }
    }

    // The earliest time a connection sends again, or a held call on one
    // times out.
    pub fn earliest(self) -> Option[Time] {
        let mut first = self.calls.earliest();
        for t in self.tcbs[..self.top] {
            if t.state != State::Free {
                first = earliest(first, t.dead);
            }
        }
        first
    }
}

// A segment received: from whom, its ports, sequence number,
// acknowledgment, window field, MSS and window scale, where its data is
// in Frame::recv() and how long, the Ethernet address it came from, and
// its flags.
struct Seg {
    src: U32,
    sport: U32,
    dport: U32,
    seq: U32,
    ack: U32,
    wnd: U32,
    mss: Word,
    ws: Option[Word],
    data: Word,
    len: Word,
    mac: Mac,
    fin: bool,
    syn: bool,
    rst: bool,
    ackf: bool,
}

// Calls.

// IP_CONNECT: connect(address a[0], port a[1]) for process `pid`: the
// answer, or None until it is open or fails.
pub fn connect(inout srv: Server, pid: Word, a: [Word; 3]) -> Option[Word] {
    let me = match index(pid) {
        Some(me) => me,
        None => return Some(E_INVAL),
    };
    // An address of 32 bits and a port of 16, neither 0.
    if a[0] == 0 || U32::new(a[0]).is_none() || a[1] <= 0 || a[1] >= PORTS {
        return Some(E_INVAL);
    }
    let addr = field(a[0]);
    let port = field(a[1]);
    // Its descriptor before anything is sent: E_MFILE sends nothing, and
    // any answer but the descriptor frees it.
    let fd = sys::reserve(pid);
    if fd < 0 {
        return Some(fd);
    }
    let hop = match ip::route(srv, addr) {
        Some(hop) => hop,
        None => return Some(E_NOROUTE),
    };
    if free(srv) <= reserved(srv) {
        return Some(E_NOSPC); // every free entry is held back for a listener
    }
    let k = match alloc(inout srv) {
        Some(k) => k,
        None => return Some(E_NOSPC),
    };
    let lport = match port_free(inout srv) {
        Some(p) => p,
        None => return Some(E_NOSPC),
    };
    begin(inout srv.tcp.tcbs[k], lport, addr, port, hop, fd, me);
    if arp::resolve(srv, hop).is_some() {
        return None; // `step` sends the SYN
    }
    match arp::ask(inout srv, hop) {
        Ok(_) => None,
        Err(e) => {
            srv.tcp.tcbs[k].state = State::Free; // no link
            Some(e)
        }
    }
}

// `connect`'s new entry `t`, from `lport` to `port` at `addr` through
// `hop`, for process `me`, whose descriptor `fd` waits for it: it waits
// for ARP, and `step` sends its SYN once the hop's address is known.
fn begin(inout t: Tcb[Time], lport: U32, addr: U32, port: U32, hop: U32, fd: Word, me: Word) {
    t.lport = lport;
    t.raddr = addr;
    t.rport = port;
    t.hop = hop;
    t.cfd = fd;
    t.cpid = Some(me);
    t.out = true;
    t.mss = MSS_DEFAULT;
    t.rcv_shift = WSCALE; // offered in our SYN; kept only if theirs says so too
    isn(inout t);
    t.state = State::ArpWait;
    ttime(inout t, Time::later);
}

// IP_LISTEN: listen(port, limit) for process `pid`, port 0 for none. The
// limit (0 is LISTEN_DEFAULT) is the most connections the port may hold
// (`count`, `input`), and a reservation: ipd holds back what the port
// does not use of it (`reserved`). The reservation is the whole limit,
// however many the port holds, so the limits of every listener together
// may not pass what UNRESERVED leaves of the NTCP entries: then E_NOSPC,
// and nothing changes. A listen again is checked without the caller's
// old limit, which it replaces.
pub fn listen(inout srv: Server, pid: Word, port: Word, limit: Word) -> Word {
    let me = match index(pid) {
        Some(me) => me,
        None => return E_INVAL,
    };
    if port < 0 || port >= PORTS {
        return E_INVAL;
    }
    let port = field(port);
    if port == field(0) {
        srv.tcp.ports[me] = field(0);
        srv.tcp.limits[me] = 0;
        return 0;
    }
    if limit < 0 {
        return E_INVAL;
    }
    // A limit past what may be reserved is refused below, whatever it is:
    // the Rust's usize::MAX for one past what a usize held.
    let limit = if limit == 0 { LISTEN_DEFAULT } else { limit };
    let mut others = 0; // everyone else's limits: each checked here, so their sum is small
    for p in 0..NPROC {
        if p != me {
            if srv.tcp.ports[p] == port {
                return E_BUSY; // another listens there
            }
            others += srv.tcp.limits[p];
        }
    }
    // The room is NTCP - UNRESERVED; a limit is compared with what the
    // others leave of it, never added to them, so no limit wraps the sum.
    let room = NTCP - UNRESERVED;
    if others > room || limit > room - others {
        return E_NOSPC;
    }
    srv.tcp.ports[me] = port;
    srv.tcp.limits[me] = limit;
    0
}

// IP_ACCEPT for process `pid`: held for `step`, unless it does not
// listen.
pub fn accept(inout srv: Server, pid: Word) -> Option[Word] {
    let me = match index(pid) {
        Some(me) => me,
        None => return Some(E_INVAL),
    };
    if srv.tcp.ports[me] == field(0) {
        return Some(E_INVAL);
    }
    srv.tcp.calls.hold(me, Held::Accept);
    None
}

// IO_READ, IO_WRITE, IO_SHUTDOWN and IO_TIMEOUT (`op`) on a connection's
// descriptor for process `pid`: a read or write (handle a[0], buffer
// a[1], n a[2]), held for `serve`, with a deadline if the connection has
// a limit; or its shutdown(handle): our FIN goes after what was written;
// or timeout(handle, read ticks a[1], write ticks a[2]): the
// connection's limits for the calls held from now on. The answer now, or
// None while it is held.
pub fn io(inout srv: Server, pid: Word, op: Word, a: [Word; 3]) -> Option[Word] {
    let h = a[0];
    let buf = a[1];
    let n = a[2];
    if h < 0 || h >= NTCP || srv.tcp.tcbs[h].state == State::Free {
        return Some(E_BADF);
    }
    if srv.tcp.tcbs[h].shut {
        // Another thread closed it with this call on its way: the kernel
        // gives a notice before the calls that wait, so `closed` did not
        // find it held.
        return Some(E_BADF);
    }
    let k = h;
    // A constant cannot be a pattern, so the operations are compared in
    // turn, in the Rust's order.
    let write = if op == IO_SHUTDOWN {
        srv.tcp.tcbs[k].wdone = true;
        return Some(0);
    } else if op == IO_TIMEOUT {
        let read = buf;
        let write = n;
        if read < 0 || write < 0 {
            return Some(E_INVAL);
        }
        srv.tcp.tcbs[k].rlimit = read;
        srv.tcp.tcbs[k].wlimit = write;
        return Some(0);
    } else if op == IO_WRITE {
        if srv.tcp.tcbs[k].wdone {
            return Some(E_PIPE); // shut down for writing
        }
        true
    } else {
        false
    };
    if n < 0 {
        return Some(E_INVAL);
    }
    if n == 0 {
        return Some(0); // nothing asked: nothing to wait for
    }
    let me = match index(pid) {
        Some(me) => me,
        None => return Some(E_INVAL),
    };
    let call = if write {
        let dead = held::deadline(srv.tcp.tcbs[k].wlimit);
        Held::Write { tcb: k, buf: buf, n: n, done: 0, dead: dead }
    } else {
        let dead = held::deadline(srv.tcp.tcbs[k].rlimit);
        Held::Read { tcb: k, buf: buf, n: n, dead: dead }
    };
    srv.tcp.calls.hold(me, call);
    None
}

// NOTE_CLOSED: handle `h` has no descriptor left: close its connection
// once what was written has gone, and drop what comes for it.
pub fn closed(inout srv: Server, h: Word) {
    if h < 0 || h >= NTCP {
        return;
    }
    srv.tcp.tcbs[h].shut = true;
    srv.tcp.tcbs[h].wdone = true;
    srv.tcp.tcbs[h].rlen = 0;
    held::closed(inout srv, h);
}

// NOTE_ENDED: process or thread `pid` has ended: forget its listening
// port and limit, so its reservation is free at once, its held call,
// and the connections it was making or had not yet accepted, resetting
// those the other end knows of.
pub fn ended(inout srv: Server, pid: Word) {
    let me = match index(pid) {
        Some(me) => me,
        None => return,
    };
    srv.tcp.calls.forget(me);
    srv.tcp.ports[me] = field(0);
    srv.tcp.limits[me] = 0;
    for k in 0..NTCP {
        let state = srv.tcp.tcbs[k].state;
        let mine = srv.tcp.tcbs[k].cpid == Some(me) || srv.tcp.tcbs[k].parent == Some(me);
        if state == State::Free || !mine {
            continue;
        }
        if state == State::SynRcvd || state == State::Est {
            rst(inout srv, k);
        }
        srv.tcp.tcbs[k].state = State::Free;
    }
}

// A free entry, cleared but for its buffers, which it takes the first
// time; None if none is free, or the heap cannot grow to give them.
// Entries are taken lowest first, so those with buffers are always the
// first few: a free one among them is taken before one without.
fn alloc(inout srv: Server) -> Option[Word] {
    let k = srv.tcp.tcbs[..].position(fn(t) t.state == State::Free)?;
    let had = srv.tcp.tcbs[k].buf;
    let buf = match had {
        Some(r) => r,
        None => Ring::take(inout srv.heap)?,
    };
    srv.tcp.tcbs[k] = Tcb::free();
    srv.tcp.tcbs[k].buf = Some(buf);
    srv.tcp.top = builtin::max(srv.tcp.top, k + 1);
    Some(k)
}

// A listener's count on `port`: the entries not Free there that are
// neither the echo service's nor outgoing, so waiting to be accepted,
// accepted, or closing, until each is free.
fn count(srv: Server, port: U32) -> Word {
    srv.tcp.tcbs[..].count(fn(t) t.state != State::Free && t.lport == port && !t.echo && !t.out)
}

// The entries listeners hold back: each one's limit less its count, at
// least 0.
fn reserved(srv: Server) -> Word {
    let mut n = 0;
    for p in 0..NPROC {
        let port = srv.tcp.ports[p];
        if port != field(0) {
            n += builtin::max(srv.tcp.limits[p] - count(srv, port), 0);
        }
    }
    n
}

// The entries that are free.
fn free(srv: Server) -> Word {
    srv.tcp.tcbs[..].count(fn(t) t.state == State::Free)
}

// A port from udp::ports::EPHEMERAL up that no connection or listener has, the
// search going on from where the last left off (bind(0)'s too); None if
// every one is taken.
fn port_free(inout srv: Server) -> Option[U32] {
    for i in 0..EPHEMERALS {
        let p = srv.ephem;
        srv.ephem = next_port(p);
        let used = srv.tcp.tcbs[..].any(fn(t) t.state != State::Free && t.lport == p);
        if !used && !srv.tcp.ports[..].any(fn(q) q == p) {
            return Some(p);
        }
    }
    None
}

// Serving.

// Before each receive: move what can be moved for each held read and
// write, then for each connection in use answer a held accept it is
// queued for, send its SYN once ARP has answered, give a connecting
// process its descriptor, send what waits to be sent, and forget a
// connection that has finished. Then set the alarm.
pub fn serve(inout srv: Server) {
    held::serve(inout srv);
    for k in 0..srv.tcp.top {
        step(inout srv, k);
    }
    srv.tcp.lower();
    srv.rearm();
}

// `serve`'s work for connection `k`.
fn step(inout srv: Server, k: Word) {
    let state = srv.tcp.tcbs[k].state;
    if state == State::Free {
        return;
    }
    // Queued for a listener whose accept is held: it takes this one.
    if state == State::Est {
        let parent = srv.tcp.tcbs[k].parent; // a copy: the accept clears it
        if let Some(p) = parent {
            if srv.tcp.calls.accepts(p) {
                held::accept(inout srv, p, k);
            }
        }
    }
    if state == State::ArpWait {
        // Waiting for ARP: has it answered?
        let hop = srv.tcp.tcbs[k].hop;
        if let Some(mac) = arp::resolve(srv, hop) {
            srv.tcp.tcbs[k].mac = mac;
            srv.tcp.tcbs[k].state = State::SynSent;
            srv.tcp.tcbs[k].tries = 0;
            ttime(inout srv.tcp.tcbs[k], Time::later);
            syn(inout srv, k);
        }
        return;
    }
    let cpid = srv.tcp.tcbs[k].cpid;
    if let Some(p) = cpid {
        // A connect waits for it.
        if state == State::Est {
            // It is open: fill the descriptor reserved at the call.
            let fd = srv.tcp.tcbs[k].cfd;
            srv.tcp.tcbs[k].cpid = None;
            let r = sys::fill(p, fd, k);
            if r < 0 {
                rst(inout srv, k);
                srv.tcp.tcbs[k].state = State::Free;
            }
            sys::reply(p, [r, 0, 0, 0]);
        } else if state == State::Dead {
            // It failed: say why, and forget it.
            let e = srv.tcp.tcbs[k].err;
            sys::reply(p, [e, 0, 0, 0]);
            srv.tcp.tcbs[k].state = State::Free;
            return;
        } else {
            return;
        }
    }
    // Read again: a connect that could not fill its descriptor has freed
    // the entry.
    let state = srv.tcp.tcbs[k].state;
    if state == State::Dead {
        let t = srv.tcp.tcbs[k].shut || srv.tcp.tcbs[k].echo || srv.tcp.tcbs[k].parent.is_some();
        if t {
            srv.tcp.tcbs[k].state = State::Free; // dead, and nobody can see it now
        }
    } else if state == State::Est {
        if srv.tcp.tcbs[k].echo {
            echo(inout srv.tcp.tcbs[k]);
        }
        if outstayed(inout srv.tcp.tcbs[k], sys::uptime) {
            rst(inout srv, k);
            srv.tcp.tcbs[k].state = State::Free;
            return;
        }
        push(inout srv, k); // send what the window takes
        linger(inout srv.tcp.tcbs[k]);
    }
}

// Connection `t`, established, has sent what it could: once nothing is
// in flight, its descriptor has closed and its FIN is acknowledged, it
// is done if the other end's FIN has come, and otherwise waits a while
// for it.
fn linger(inout t: Tcb[Time]) {
    if t.una != t.nxt || !t.shut || !t.fin_acked {
        return; // something is in flight, or not closed
    }
    if t.fin_rcvd {
        t.state = State::Free; // closed both ways: done
    } else if t.dead.is_none() {
        t.dead = Some(Time::later(LINGER));
    }
}

// The alarm has gone off: answer each held call whose time limit has
// passed (held.tst); for each connection whose time has come, send
// again what is in flight, or give up on it after TRIES; probe a closed
// window that stayed closed; forget a closed one that has lingered.
pub fn timers(inout srv: Server) {
    held::expire(inout srv, Time::now());
    for k in 0..srv.tcp.top {
        if srv.tcp.tcbs[k].state == State::Free {
            continue;
        }
        let dead = match srv.tcp.tcbs[k].dead {
            Some(dead) => dead,
            None => continue,
        };
        if dead > Time::now() {
            continue;
        }
        srv.tcp.tcbs[k].dead = None;
        let state = srv.tcp.tcbs[k].state;
        if state == State::Est && srv.tcp.tcbs[k].una == srv.tcp.tcbs[k].nxt {
            if srv.tcp.tcbs[k].fin_acked {
                srv.tcp.tcbs[k].state = State::Free; // lingered after closing: forget it
            } else {
                srv.tcp.tcbs[k].persist = true; // a closed window stayed closed: probe it
                push(inout srv, k);
                srv.tcp.tcbs[k].persist = false;
            }
            continue;
        }
        srv.tcp.tcbs[k].tries += 1;
        if srv.tcp.tcbs[k].tries > TRIES {
            if state == State::SynRcvd {
                srv.tcp.tcbs[k].state = State::Free; // never finished its handshake
            } else {
                if state == State::Est {
                    rst(inout srv, k);
                }
                die(inout srv.tcp.tcbs[k], E_TIMEDOUT);
            }
            continue;
        }
        if state == State::ArpWait {
            let hop = srv.tcp.tcbs[k].hop; // ask ARP again
            let _ = arp::ask(inout srv, hop);
        } else if state == State::Est {
            goback(inout srv, k);
        } else {
            syn(inout srv, k);
        }
        // The next wait is counted from now, once it has gone (RFC 6298, 5.5
        // and 5.6), not from before: sending a window again can take longer
        // than the wait, and the alarm, due by the next receive, would then
        // come again before anything that came meanwhile, such as the ACKs
        // that make sending it again needless.
        back_off(inout srv.tcp.tcbs[k], Time::later);
    }
}

// Input.

// The frame received holds a TCP segment of `n` octets at `at`, after the
// IP header: hand it to its connection, start a connection for a
// listener's SYN, or refuse it.
pub fn input(inout srv: Server, at: Word, n: Word) {
    let f = Frame::recv();
    if n < TCPHDR {
        return;
    }
    let src = f.get_n(ISRC, 4);
    if f.sum(at, n, ip::ipv4::pseudo(src, srv.addr, TCP, n)) != field(0) {
        return; // damaged
    }
    let hl = builtin::bsh(f.get(at + OFF), -4) * 4; // the header's length, at most 60
    if hl < TCPHDR || hl > n {
        return;
    }
    let flags = f.get(at + FLAGS);
    let opens = builtin::band(flags, F_SYN) != 0; // a SYN may say its MSS and window scale
    let (mss, ws) = if opens { options(at, hl) } else { (MSS_DEFAULT, None) };
    let s = Seg {
        src: src,
        sport: f.get_n(at + SPORT, 2),
        dport: f.get_n(at + DPORT, 2),
        seq: f.get_n(at + SEQ, 4),
        ack: f.get_n(at + ACK, 4),
        wnd: f.get_n(at + WND, 2),
        mss: mss,
        ws: ws,
        data: at + hl,
        len: n - hl,
        mac: f.get_mac(SRC),
        fin: builtin::band(flags, F_FIN) != 0,
        syn: opens,
        rst: builtin::band(flags, F_RST) != 0,
        ackf: builtin::band(flags, F_ACK) != 0,
    };
    if let Some(k) = find(srv, s) {
        arrive(inout srv, k, s);
        return;
    }
    if s.rst {
        return; // never answer a reset
    }
    if !s.syn || s.ackf {
        refuse(inout srv, s);
        return;
    }
    // Past its listener's limit, or with no entry free that another
    // listener does not hold back (entries counted to nobody, as a
    // thread's accepted ones once it listens elsewhere, may have taken
    // some), or for the echo service none that any listener does not, the
    // SYN is dropped, never reset: it will come again, as when no entry is
    // free. A port of 0 is nobody's: `ports` holds 0 for a process that
    // does not listen.
    let who = srv.tcp.ports[..].position(fn(p) p != field(0) && p == s.dport);
    match who {
        Some(w) => {
            // What others hold back: all that is, less this listener's
            // own (limit - used, which `reserved` counts), added to the
            // free count rather than taken from `reserved`, so nothing
            // wraps.
            let used = count(srv, s.dport);
            let limit = srv.tcp.limits[w];
            if used >= limit || free(srv) + (limit - used) <= reserved(srv) {
                return;
            }
        }
        None => {
            if s.dport.word() != ECHO {
                refuse(inout srv, s); // nobody: the echo service takes port 7
                return;
            }
            if free(srv) <= reserved(srv) {
                return;
            }
        }
    }
    let k = match alloc(inout srv) {
        Some(k) => k,
        None => return, // no room now; the SYN will come again
    };
    answer_syn(inout srv.tcp.tcbs[k], s, who);
    syn(inout srv, k);
}

// The new entry `t` answers SYN `s`, for listener `who` or, with none,
// the echo service: from where it came, as its options say.
fn answer_syn(inout t: Tcb[Time], s: Seg, who: Option[Word]) {
    t.parent = who;
    t.echo = who.is_none();
    t.lport = s.dport;
    t.raddr = s.src;
    t.rport = s.sport;
    t.mac = s.mac; // answer where it came from
    t.scale(s.ws);
    t.peer_window(s.wnd, true);
    t.mss = s.mss;
    t.rcv = s.seq.wrapping_add(field(1));
    isn(inout t);
    t.state = State::SynRcvd;
    ttime(inout t, Time::later);
}

// The MSS and window scale a SYN's options at `at`, its header `hl` long,
// say: MSS_DEFAULT and None if they do not, and an MSS never more than
// MSS, what a frame carries. An option's length and value may lie past
// the header, as the assembly server read them, but never past octet 137
// of the frame (a header of 60 after one of 60), inside its window.
fn options(at: Word, hl: Word) -> (Word, Option[Word]) {
    let f = Frame::recv();
    let mut mss = MSS_DEFAULT;
    let mut ws: Option[Word] = None;
    // at + hl is within the frame (input checked hl against n), and each
    // step on is at most 255: no sum here comes near wrapping.
    let mut o = at + TCPHDR;
    while o < at + hl {
        match f.get(o) {
            0 => break, // the end of them
            1 => o += 1, // no operation
            kind => {
                let len = f.get(o + 1);
                if len < 2 {
                    break;
                }
                if kind == 2 && len == 4 {
                    let v = f.get_n(o + 2, 2).word();
                    if v > 0 {
                        mss = builtin::min(v, MSS);
                    }
                }
                if kind == 3 && len == 3 {
                    ws = Some(f.get(o + 2)); // an octet: Tcb::scale clamps it
                }
                o += len;
            }
        }
    }
    (mss, ws)
}

// The connection segment `s` belongs to: one whose SYN is out or in.
fn find(srv: Server, s: Seg) -> Option[Word] {
    srv.tcp.tcbs[..].position(fn(t) {
        t.state != State::Free
            && t.state != State::ArpWait
            && t.lport == s.dport
            && t.rport == s.sport
            && t.raddr == s.src
    })
}

// Answer segment `s`, which has no connection, with a reset: from where
// it says we are, or acknowledging all of it.
fn refuse(inout srv: Server, s: Seg) {
    let mut h = Head {
        lport: s.dport,
        raddr: s.src,
        rport: s.sport,
        mac: s.mac,
        rcv: field(0),
        wnd: field(0),
        ws: None,
    };
    if s.ackf {
        send(inout srv, h, F_RST, s.ack, no_data());
    } else {
        // What it occupies: its data, below a frame's length, and a SYN
        // and a FIN, one each.
        let n = s.len + (if s.syn { 1 } else { 0 }) + (if s.fin { 1 } else { 0 });
        h.rcv = s.seq.wrapping_add(field(n));
        send(inout srv, h, F_RST + F_ACK, field(0), no_data());
    }
}

// Segment `s` is for connection `k`.
fn arrive(inout srv: Server, k: Word, s: Seg) {
    let state = srv.tcp.tcbs[k].state;
    if state == State::Dead {
        return;
    }
    if state == State::SynSent {
        synsent(inout srv, k, s);
        return;
    }
    if s.rst {
        // A reset, if it is in order.
        if s.seq != srv.tcp.tcbs[k].rcv {
            return;
        }
        if state == State::SynRcvd {
            srv.tcp.tcbs[k].state = State::Free; // never accepted: forget it
        } else {
            die(inout srv.tcp.tcbs[k], E_RESET);
        }
        return;
    }
    if s.syn {
        // Its SYN again: our answer was lost (or our ACK of its SYN+ACK).
        if state == State::SynRcvd {
            syn(inout srv, k);
        } else {
            ack(inout srv, k);
        }
        return;
    }
    if !s.ackf {
        return; // after a SYN, every segment has ACK
    }
    if state == State::SynRcvd {
        // The end of the handshake.
        if s.ack != srv.tcp.tcbs[k].nxt {
            refuse(inout srv, s);
            return;
        }
        established(inout srv.tcp.tcbs[k], s);
    } else {
        acked(inout srv.tcp.tcbs[k], s.ack, s.wnd, sys::time, Time::later);
    }
    take(inout srv, k, s);
}

// Connection `t`'s handshake ends with segment `s`'s ACK of its SYN+ACK.
fn established(inout t: Tcb[Time], s: Seg) {
    t.una = s.ack;
    t.state = State::Est;
    t.dead = None;
    t.tries = 0;
    t.peer_window(s.wnd, false);
}

// Take segment `s`'s data, and its FIN, for connection `k`, in order;
// what came before is dropped, and so is what is out of order. Say what
// we have.
fn take(inout srv: Server, k: Word, s: Seg) {
    let mut data = s.data;
    let mut len = s.len;
    if len == 0 && !s.fin {
        return; // nothing to take
    }
    let rcv = srv.tcp.tcbs[k].rcv;
    if s.seq != rcv {
        // Partly again (a probe's octet taken, say): drop what we have.
        let again = rcv.wrapping_sub(s.seq).word();
        if again >= len {
            ack(inout srv, k); // all of it again, or out of order
            return;
        }
        len -= again;
        data += again;
    }
    keep(inout srv.tcp.tcbs[k], data, len, s.fin);
    ack(inout srv, k);
}

// Connection `t` takes the `len` octets at `data` in the frame received,
// the next it expects, and a FIN after them with `fin`: as many as fit,
// or none once its descriptor has closed, as nobody will read them; the
// FIN only with all of them.
fn keep(inout t: Tcb[Time], data: Word, len: Word, fin: bool) {
    if t.fin_rcvd {
        return;
    }
    let mut n = len;
    if !t.shut {
        n = builtin::min(n, TBUF - t.rlen);
        frame::copy([Frame::recv().piece(data, n), Piece::none()], t.rx(t.rlen, n));
        t.rlen += n;
    }
    let mut rcv = t.rcv.wrapping_add(field(n));
    if n == len && fin {
        t.fin_rcvd = true; // all of it: its FIN too
        rcv = rcv.wrapping_add(field(1));
    }
    t.rcv = rcv;
}

// Segment `s` is for connection `k`, whose SYN is out: it should be the
// SYN+ACK.
fn synsent(inout srv: Server, k: Word, s: Seg) {
    if !s.ackf {
        return;
    }
    if s.ack != srv.tcp.tcbs[k].nxt {
        if !s.rst {
            refuse(inout srv, s); // it acknowledges something else
        }
        return;
    }
    if s.rst {
        die(inout srv.tcp.tcbs[k], E_REFUSED); // nothing listens there
        return;
    }
    if !s.syn {
        return;
    }
    opened(inout srv.tcp.tcbs[k], s);
    ack(inout srv, k);
}

// Connection `t`'s SYN is answered by SYN+ACK `s`: it is open.
fn opened(inout t: Tcb[Time], s: Seg) {
    t.rcv = s.seq.wrapping_add(field(1));
    t.una = s.ack;
    t.scale(s.ws); // ours was offered: kept if theirs says so too
    t.peer_window(s.wnd, true);
    t.mss = s.mss;
    t.state = State::Est;
    t.dead = None;
    t.tries = 0;
}

// Output.

// Connection `k`, established: send what waits in its transmit buffer
// past what is in flight, a segment at a time, as much as the other
// end's window takes, and its FIN after the last octet once nothing more
// will be written (tcb::next_segment says what each is).
fn push(inout srv: Server, k: Word) {
    loop {
        match next_segment(inout srv.tcp.tcbs[k], sys::time, Time::later) {
            Some((n, out, fin)) => data(inout srv, k, n, out, fin),
            None => return,
        }
    }
}

// Connection `k`'s oldest octet out was not acknowledged in time: send
// everything from it again.
fn goback(inout srv: Server, k: Word) {
    rewind(inout srv.tcp.tcbs[k]);
    push(inout srv, k);
}

// Send connection `k` a segment of `n` octets from its transmit buffer,
// `out` past the oldest not acknowledged, and its FIN with `fin`.
fn data(inout srv: Server, k: Word, n: Word, out: Word, fin: bool) {
    let flags = F_ACK + (if fin { F_FIN } else { 0 }) + (if n > 0 { F_PSH } else { 0 });
    let seq = srv.tcp.tcbs[k].una.wrapping_add(field(out));
    let h = srv.tcp.tcbs[k].head(false);
    let d = srv.tcp.tcbs[k].tx(out, n);
    send(inout srv, h, flags, seq, d);
}

// Send connection `k` its SYN, or SYN+ACK if it answers one.
fn syn(inout srv: Server, k: Word) {
    let flags = if srv.tcp.tcbs[k].state == State::SynRcvd { F_SYN + F_ACK } else { F_SYN };
    let h = srv.tcp.tcbs[k].head(true);
    let seq = srv.tcp.tcbs[k].una;
    send(inout srv, h, flags, seq, no_data());
}

// Send connection `k` a bare ACK.
pub fn ack(inout srv: Server, k: Word) {
    let h = srv.tcp.tcbs[k].head(false);
    let seq = srv.tcp.tcbs[k].nxt;
    send(inout srv, h, F_ACK, seq, no_data());
}

// Reset connection `k`: once open, from no further on than its window
// reaches, as the other end drops a reset outside it (RFC 9293, 3.10.7.4),
// as a probe of a closed window is.
fn rst(inout srv: Server, k: Word) {
    let h = srv.tcp.tcbs[k].head(false);
    let una = srv.tcp.tcbs[k].una;
    let mut out = srv.tcp.tcbs[k].nxt.wrapping_sub(una).word();
    if srv.tcp.tcbs[k].state == State::Est {
        out = builtin::min(out, srv.tcp.tcbs[k].wnd);
    }
    let seq = una.wrapping_add(field(out));
    send(inout srv, h, F_RST + F_ACK, seq, no_data());
}

// No data: a segment of flags alone. The Rust's NO_DATA, a function since
// a Tryst const holds no array of structs.
fn no_data() -> [Piece; 2] {
    [Piece::none(), Piece::none()]
}

// Send a segment as `h` says: `flags`, sequence number `seq`, the data in
// `d`'s pieces, acknowledging `h.rcv` if the flags have ACK, and with the
// MSS option if they have SYN, and the window scale `h.ws` if it has one.
// How the send went is not looked at: what is lost is sent again, so it
// is queued for the sender thread rather than waited for (tx.tst).
fn send(inout srv: Server, h: Head, flags: Word, seq: U32, d: [Piece; 2]) {
    let f = tx::next(srv.tx); // a slot of the send ring
    let t = IHDR; // the TCP header
    let syn = builtin::band(flags, F_SYN) != 0;
    let ws = if syn { h.ws } else { None };
    let hl = TCPHDR + (if syn { 4 } else { 0 }) + (if ws.is_some() { 4 } else { 0 });
    f.put_n(t + SPORT, h.lport, 2);
    f.put_n(t + DPORT, h.rport, 2);
    f.put_n(t + SEQ, seq, 4);
    f.put_n(t + ACK, if builtin::band(flags, F_ACK) != 0 { h.rcv } else { field(0) }, 4);
    f.put(t + OFF, builtin::bsh(hl / 4, 4)); // hl is 20 to 28
    f.put(t + FLAGS, flags);
    f.put_n(t + WND, h.wnd, 2); // the window: the room to receive
    f.put_n(t + CSUM, field(0), 2);
    f.put_n(t + URG, field(0), 2);
    if syn {
        f.put(t + TCPHDR, 2); // kind 2, 4 long: our MSS
        f.put(t + TCPHDR + 1, 4);
        f.put_n(t + TCPHDR + 2, field(MSS), 2);
    }
    if let Some(shift) = ws {
        f.put(t + TCPHDR + 4, 1); // no operation, then kind 3, 3 long
        f.put(t + TCPHDR + 5, 3);
        f.put(t + TCPHDR + 6, 3);
        f.put(t + TCPHDR + 7, shift);
    }
    let n = d[0].len() + d[1].len();
    frame::copy(d, [f.piece(t + hl, n), Piece::none()]);
    let len = hl + n;
    let sum = f.sum(t, len, ip::ipv4::pseudo(srv.addr, h.raddr, TCP, len));
    f.put_n(t + CSUM, sum, 2);
    ip::queue(inout srv, f, h.mac, h.raddr, TCP, len);
}

// Give connection `t` its first sequence number, from the clock: its
// SYN's.
fn isn(inout t: Tcb[Time]) {
    t.una = U32::wrap(sys::time()); // the clock modulo 2^32
    t.nxt = t.una.wrapping_add(field(1));
}

// What the other modules take of this one (the port keeps these
// signatures, which ip.tst is written against).

pub const TCP: Word = 6; // the protocol number
