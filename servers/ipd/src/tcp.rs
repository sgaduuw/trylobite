//! TCP, as the assembly server's ip_connect, ip_listen, ip_tserve,
//! ip_ttimers, ip_tcp, ip_tseg, ip_tpush and ip_tsend did it.
//!
//! A connection is an entry in a table of `NTCP`; its number is the
//! handle its descriptor names (reserved before the work and filled last,
//! SYS_RESERVE and SYS_FILL). IP_CONNECT makes one, IP_LISTEN and
//! IP_ACCEPT take them, and IO_READ, IO_WRITE, IO_SHUTDOWN and IO_TIMEOUT
//! reach it through the descriptor; its last descriptor closing
//! (NOTE_CLOSED) closes it. A connection to port 7 that nobody listens
//! on is the echo service.
//!
//! Each listener has a limit (IP_LISTEN): the most entries its port may
//! hold at once, waiting to be accepted, accepted or closing (`count`;
//! not the echo service's, nor outgoing ones, which may share a port
//! with a listener). A SYN past it is dropped, never reset, and the
//! client sends it again, as when no entry is free. The limit is also a
//! reservation: what a listener does not use of it is held back
//! (`reserved`), so an outgoing connection, or a SYN to the echo
//! service, takes an entry only while more are free than are held back;
//! otherwise the connect is E_NOSPC and the SYN is dropped. A listener's
//! own SYN may take what it holds back and what nobody does, never what
//! another listener holds back: entries counted to no listener (a
//! thread's accepted ones once it listens on another port, the
//! unaccepted ones of one that stopped, a stopped service's closing
//! ones) can leave fewer free than are held back. The limits together
//! leave `UNRESERVED` entries that no reservation covers.
//! Counting walks the table on each SYN and connect: no running counts
//! to keep in step.
//!
//! Each connection holds `TBUF` octets to send, from the oldest not yet
//! acknowledged, and as many received and not yet read, in two buffers
//! from the heap, each a ring: what is taken from its front moves its
//! start on, and nothing is moved. An entry takes its pair the first time
//! it opens a connection and keeps it for the next it opens (entries are
//! taken lowest first, so the free entries are the free list): the heap
//! grows to the most connections open at once, and no further. Entry 0's pair
//! is taken at startup, so that one connection opens however short memory
//! has run since; another that finds the heap cannot grow is refused as
//! one that finds no entry free.
//!
//! Segments carry up to `MSS` octets, a page-sized frame's, or what the
//! other end's MSS says. Windows scale (RFC 7323) when both SYNs say so:
//! ours counts `1 << WSCALE` octets, the other end's what its SYN said,
//! and neither a SYN's own window. The window slides: as many segments go
//! as the other end's window takes, and what is acknowledged makes room
//! for more. Without an acknowledgement for the oldest octet out for its
//! RTO, everything from it is sent again (go-back-N, as received segments out
//! of order are dropped), and the RTO doubles. The RTO comes from
//! measured round trips, as RFC 6298 has it: one segment at a time is
//! timed, never one sent again (Karn's rule). Sequence numbers are
//! modulo 2^32. There is no TIME-WAIT: a connection is forgotten once
//! both FINs are acknowledged and its descriptor has closed.
//!
//! Calls wait as held calls, one per calling thread (held.rs, by the
//! thread's number): a read, a write or an accept; a listener and its
//! accepts belong to the thread that listened. A read or write on a
//! connection with a time limit (IO_TIMEOUT) answers E_TIMEDOUT when it
//! waits that long, a write with how much went in if some did. A
//! connect waits in its connection (`Tcb::cpid`).
//! `serve`, before each receive, moves what it can for each and answers
//! those that are done.
//!
//! Every move of a connection's octets goes through `frame::copy`, and
//! the assembly leaf, or the kernel's copies to and from a client, a
//! piece at a time: a ring's octets are at most two pieces, up to its end
//! and on from its start.
//!
//! What a segment's fields hold is `B32`, and sequence numbers are
//! added and subtracted modulo 2^32 on it; a length, a window or an MSS
//! read from one is a `usize`, below 2^16 or a scaled window's 2^30; what
//! a client or the kernel gives is a `Word`, checked into those once.

use crate::frame::{self, Frame, Mac, Piece, Ring, SRC, ZERO, field};
use crate::held::{self, Held};
use crate::ip::{self, IHDR, ISRC};
use crate::layout::index::{FRAME_MAX, LISTEN_DEFAULT, NHANDLE, PAGE, UNRESERVED};
use crate::layout::word::{E_BADF, E_BUSY, E_INVAL, E_NOROUTE, E_NOSPC, E_PIPE};
use crate::layout::word::{E_REFUSED, E_RESET, E_TIMEDOUT, IO_SHUTDOWN, IO_TIMEOUT, IO_WRITE};
use crate::sys::word;
use crate::udp::{ECHO, EPHEMERALS, PORTS, next_port};
use crate::{NP, Server, Time, arp, earliest, index, sys};
use trynum::{B32, Word};

/// The IP protocol.
pub const TCP: u8 = 6;
/// Connections, their handles 0 to NTCP - 1 (include/layout.s), as an
/// index.
pub const NTCP: usize = crate::layout::index::NTCP;
/// The most a segment carries: what a frame of FRAME_MAX holds past its
/// Ethernet, IP and TCP headers. Our MSS, and the most we send whatever
/// theirs says.
pub const MSS: usize = FRAME_MAX - 54;
/// A segment, when the other end does not say.
const MSS_DEFAULT: usize = 536;
/// Octets a connection holds each way: four pages, four whole segments.
pub const TBUF: usize = 4 * PAGE;
/// Our window scale: the window we offer counts 4 octets, once both ends
/// scale.
pub const WSCALE: u8 = 2;
/// The most a shift can be (RFC 7323): a larger one is taken as this.
const WSMAX: u8 = 14;
/// The most a window field holds.
const WMAX: usize = 65_535;
/// Ticks before a segment is sent again, until a round trip has been
/// measured, and the least and most it can be.
const RTO: Word = Word::new(1_000_000);
const RTOMIN: Word = Word::new(100_000);
const RTOMAX: Word = Word::new(2_400_000);
/// The longest round trip `rtt` takes as it is: one longer counts as this.
/// An eighth of the largest word, so that its sums (`7 * srtt + r`, and
/// `srtt + 4 * rttvar`) stay in a word. Far past `RTOMAX`, so the RTO is
/// the same; only the smoothed round trip that later ones start from is
/// less.
const RTTMAX: Word = Word::new(476_599_842_811); // (3^27 - 1) / 2 / 8, rounded down
/// How many times a segment is sent again before giving up.
const TRIES: usize = 6;
/// Ticks a closed connection waits for the other end's FIN.
const LINGER: Word = Word::new(600_000);
const _: () = assert!(TBUF % 3 == 0, "each buffer starts a word");
const _: () = assert!(TBUF >> WSCALE <= WMAX, "the window field holds a scaled buffer");
const _: () = assert!(IHDR + TCPHDR + MSS <= FRAME_MAX, "a segment fits a frame");
const _: () = assert!(NTCP <= NHANDLE, "a connection's handle is its number");

/// A TCP header, from its start.
const SPORT: usize = 0;
const DPORT: usize = 2;
const SEQ: usize = 4;
const ACK: usize = 8;
const OFF: usize = 12; // its length in words, times 16
const FLAGS: usize = 13;
const WND: usize = 14;
const CSUM: usize = 16;
const URG: usize = 18;
const TCPHDR: usize = 20; // past a header without options

/// The flags, as the header's octet 13 holds them.
const F_FIN: u8 = 1;
const F_SYN: u8 = 2;
const F_RST: u8 = 4;
const F_PSH: u8 = 8;
const F_ACK: u8 = 16;

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum State {
    Free,
    ArpWait, // waiting for ARP before its SYN
    SynSent, // SYN sent, waiting for SYN+ACK
    SynRcvd, // SYN+ACK sent, waiting for the ACK
    Est,     // established
    Dead,    // reset or timed out: `err` says which
}

/// A connection.
#[derive(Clone, Copy)]
pub struct Tcb {
    pub state: State,
    lport: B32,      // our port,
    pub raddr: B32,  // the other end's address,
    pub rport: B32,  // its port,
    mac: Mac,        // and the next hop's Ethernet address
    hop: B32,        // the next hop, while ARP is asked
    una: B32,        // the oldest octet not acknowledged
    nxt: B32,        // the next octet to send
    rcv: B32,        // the next octet expected
    wnd: usize,      // the other end's window, in octets, below 2^30
    mss: usize,      // and its largest segment, at most `MSS`
    snd_shift: u8,   // what the other end's window field is shifted by,
    rcv_shift: u8,   // and ours (WSCALE once both SYNs say so; ours offers it)
    pub len: usize,  // octets in the transmit buffer, from `una`,
    tstart: usize,   // from here in its ring
    dead: Option<Time>, // when to send again
    tries: usize,    // times sent so far
    pub rlen: usize, // octets received, not yet read,
    rstart: usize,   // from here in its ring
    fin_sent: bool,  // our FIN is sent,
    fin_acked: bool, // acknowledged,
    pub fin_rcvd: bool, // and the other end's has come
    shut: bool,      // its last descriptor has closed: what comes is dropped
    pub parent: Option<usize>, // the listener, until accepted
    cpid: Option<usize>, // the connecting process, until answered
    cfd: Word,       // the descriptor reserved for `cpid`
    pub err: Word,   // `Dead`: E_RESET, E_TIMEDOUT, E_REFUSED
    pub rlimit: Word, // ticks a read waits for data (IO_TIMEOUT), 0 for ever,
    pub wlimit: Word, // and a write for room
    wdone: bool,     // nothing more will be written: our FIN follows
    echo: bool,      // the echo service's connection
    pub out: bool,   // made by IP_CONNECT, not accepted from a SYN
    rto: Word,       // ticks before sending again (0: `RTO`)
    srtt: Word,      // the round trip, smoothed (0: not measured),
    rttvar: Word,    // and how much it varies
    rt_sent: Option<Word>, // when the segment being timed went,
    rt_seq: B32,     // and the sequence number past its end
    probe: bool,     // an octet probes a closed window
    persist: bool,   // the time has come to probe one
    buf: Option<Ring>, // its rings, once it has opened (`alloc`)
}

impl Tcb {
    /// A free entry, its buffers not yet taken (`alloc`).
    pub const FREE: Tcb = Tcb {
        state: State::Free,
        lport: ZERO,
        raddr: ZERO,
        rport: ZERO,
        mac: Mac::NONE,
        hop: ZERO,
        una: ZERO,
        nxt: ZERO,
        rcv: ZERO,
        wnd: 0,
        mss: 0,
        snd_shift: 0,
        rcv_shift: 0,
        len: 0,
        tstart: 0,
        dead: None,
        tries: 0,
        rlen: 0,
        rstart: 0,
        fin_sent: false,
        fin_acked: false,
        fin_rcvd: false,
        shut: false,
        parent: None,
        cpid: None,
        cfd: Word::ZERO,
        err: Word::ZERO,
        rlimit: Word::ZERO,
        wlimit: Word::ZERO,
        wdone: false,
        echo: false,
        out: false,
        rto: Word::ZERO,
        srtt: Word::ZERO,
        rttvar: Word::ZERO,
        rt_sent: None,
        rt_seq: ZERO,
        probe: false,
        persist: false,
        buf: None,
    };

    /// Where `n` octets of the transmit buffer are, `at` past `una`'s
    /// (none before it has rings, which it has once it is not `Free`).
    pub fn tx(&self, at: usize, n: usize) -> [Piece; 2] {
        match self.buf {
            Some(r) => r.pieces(false, self.tstart, at, n),
            None => [Piece::NONE; 2],
        }
    }

    /// Where `n` octets of the receive buffer are, `at` past the first
    /// not yet read.
    pub fn rx(&self, at: usize, n: usize) -> [Piece; 2] {
        match self.buf {
            Some(r) => r.pieces(true, self.rstart, at, n),
            None => [Piece::NONE; 2],
        }
    }

    /// The first `n` octets of the transmit buffer need not be kept.
    fn tx_drop(&mut self, n: usize) {
        self.tstart = frame::wrap(self.tstart + n);
        self.len -= n;
    }

    /// The first `n` octets of the receive buffer have been read.
    pub fn rx_drop(&mut self, n: usize) {
        self.rstart = frame::wrap(self.rstart + n);
        self.rlen -= n;
    }

    /// What its segments say of it: the two ends, what it expects, and its
    /// window, the room it has: in octets on a SYN, shifted by `rcv_shift`
    /// after, never more than the field holds; and with `syn`, the window
    /// scale it offers, if it does.
    fn head(&self, syn: bool) -> Head {
        let room = TBUF - self.rlen;
        let wnd = if syn { room } else { room >> self.rcv_shift };
        let offer = syn && self.rcv_shift != 0;
        Head {
            lport: self.lport,
            raddr: self.raddr,
            rport: self.rport,
            mac: self.mac,
            rcv: self.rcv,
            wnd: field(wnd.min(WMAX)),
            ws: if offer { Some(self.rcv_shift) } else { None },
        }
    }

    /// The other end's window is `field`: in octets on a SYN, shifted by
    /// `snd_shift` after: a field below 2^16 by at most `WSMAX`, below 2^30.
    fn peer_window(&mut self, field: B32, syn: bool) {
        let wnd = field.to_usize();
        self.wnd = if syn { wnd } else { wnd << self.snd_shift };
    }

    /// Scale windows, or not, as a SYN's window-scale option `ws` says
    /// (None: it had none): both ways if it had one, ours by `WSCALE`.
    fn scale(&mut self, ws: Option<u8>) {
        match ws {
            Some(shift) => (self.snd_shift, self.rcv_shift) = (shift.min(WSMAX), WSCALE),
            None => (self.snd_shift, self.rcv_shift) = (0, 0),
        }
    }
}

pub struct Tcp {
    pub tcbs: &'static mut [Tcb; NTCP],
    ports: &'static mut [B32; NP], // each process's listening port, 0 for none,
    limits: &'static mut [usize; NP], // and the most connections it may hold, 0 for none
    pub calls: held::Calls,
}

impl Tcp {
    /// With `ports` and `limits` all 0, `calls` all None and `tcbs` all
    /// `Tcb::FREE`, entry 0 with the rings `first`.
    pub fn new(
        ports: &'static mut [B32; NP],
        limits: &'static mut [usize; NP],
        calls: &'static mut [Option<Held>; NP],
        tcbs: &'static mut [Tcb; NTCP],
        first: Ring,
    ) -> Tcp {
        tcbs[0].buf = Some(first);
        Tcp { tcbs, ports, limits, calls: held::Calls::new(calls) }
    }

    /// The earliest time a connection sends again, or a held call on one
    /// times out.
    pub fn earliest(&self) -> Option<Time> {
        let mut first = self.calls.earliest();
        for t in self.tcbs.iter().filter(|t| t.state != State::Free) {
            first = earliest(first, t.dead);
        }
        first
    }
}

/// A segment's ends and what it acknowledges and offers.
#[derive(Clone, Copy)]
struct Head {
    lport: B32,
    raddr: B32,
    rport: B32,
    mac: Mac,
    rcv: B32,
    wnd: B32,          // the field
    ws: Option<u8>,    // a SYN's window-scale option
}

/// A segment received: from whom, its ports, sequence number,
/// acknowledgment, window field, MSS and window scale, where its data is
/// in `Frame::RECV` and how long, the Ethernet address it came from, and
/// its flags.
struct Seg {
    src: B32,
    sport: B32,
    dport: B32,
    seq: B32,
    ack: B32,
    wnd: B32,
    mss: usize,
    ws: Option<u8>,
    data: usize,
    len: usize,
    mac: Mac,
    fin: bool,
    syn: bool,
    rst: bool,
    ackf: bool,
}

// --- Calls ------------------------------------------------------------------

/// IP_CONNECT: connect(address `a[0]`, port `a[1]`) for process `pid`.
/// The answer now, or None while it opens.
pub fn connect(srv: &mut Server, pid: Word, a: [Word; 3]) -> Option<Word> {
    let [addr, port, _] = a;
    let Some(me) = index(pid) else { return Some(E_INVAL) };
    // An address of 32 bits and a port of 16, neither 0.
    let addr = B32::from_word(addr).filter(|&a| a != ZERO);
    let port = B32::from_word(port).filter(|&p| p != ZERO && p < PORTS);
    let (Some(addr), Some(port)) = (addr, port) else { return Some(E_INVAL) };
    // Its descriptor before anything is sent: E_MFILE sends nothing, and
    // any answer but the descriptor frees it.
    let fd = sys::reserve(pid);
    if fd < Word::ZERO {
        return Some(fd);
    }
    let Some(hop) = ip::route(srv, addr) else { return Some(E_NOROUTE) };
    if free(srv) <= reserved(srv) {
        return Some(E_NOSPC); // every free entry is held back for a listener
    }
    let Some(k) = alloc(srv) else { return Some(E_NOSPC) };
    let Some(lport) = port_free(srv) else { return Some(E_NOSPC) };
    let t = &mut srv.tcp.tcbs[k];
    t.lport = lport;
    t.raddr = addr;
    t.rport = port;
    t.hop = hop;
    t.cfd = fd;
    t.cpid = Some(me);
    t.out = true;
    t.mss = MSS_DEFAULT;
    t.rcv_shift = WSCALE; // offered in our SYN; kept only if theirs says so too
    isn(t);
    t.state = State::ArpWait; // `serve` sends the SYN once the hop's address is known
    ttime(t);
    if arp::resolve(srv, hop).is_some() {
        return None;
    }
    match arp::ask(srv, hop) {
        Ok(()) => None,
        Err(e) => {
            srv.tcp.tcbs[k].state = State::Free; // no link
            Some(e)
        }
    }
}

/// IP_LISTEN: listen(port, limit) for process `pid`, port 0 for none. The
/// limit (0 is `LISTEN_DEFAULT`) is the most connections the port may
/// hold (`count`, `input`), and a reservation: ipd holds back what the
/// port does not use of it (`reserved`). The reservation is the whole
/// limit, however many the port holds, so the limits of every listener
/// together may not pass what `UNRESERVED` leaves of the `NTCP` entries:
/// then E_NOSPC, and nothing changes. A listen again is checked without
/// the caller's old limit, which it replaces.
pub fn listen(srv: &mut Server, pid: Word, port: Word, limit: Word) -> Word {
    let Some(me) = index(pid) else { return E_INVAL };
    let Some(port) = B32::from_word(port).filter(|&p| p < PORTS) else { return E_INVAL };
    if port == ZERO {
        srv.tcp.ports[me] = ZERO;
        srv.tcp.limits[me] = 0;
        return Word::ZERO;
    }
    if limit < Word::ZERO {
        return E_INVAL;
    }
    // A limit past what a usize holds is past what may be reserved too:
    // the most, so that the check below refuses it.
    let limit = match limit.to_usize() {
        Some(0) => LISTEN_DEFAULT,
        Some(limit) => limit,
        None => usize::MAX,
    };
    let mut others = 0; // everyone else's limits: each checked here, so their sum is small
    for p in (0..NP).filter(|&p| p != me) {
        if srv.tcp.ports[p] == port {
            return E_BUSY; // another listens there
        }
        others += srv.tcp.limits[p];
    }
    // The room is NTCP - UNRESERVED; a limit is compared with what the
    // others leave of it, never added to them, so no limit wraps the sum.
    let room = NTCP - UNRESERVED;
    if others > room || limit > room - others {
        return E_NOSPC;
    }
    srv.tcp.ports[me] = port;
    srv.tcp.limits[me] = limit;
    Word::ZERO
}

/// IP_ACCEPT: accept() for process `pid`: held for `serve`, unless it
/// does not listen.
pub fn accept(srv: &mut Server, pid: Word) -> Option<Word> {
    let Some(me) = index(pid) else { return Some(E_INVAL) };
    if srv.tcp.ports[me] == ZERO {
        return Some(E_INVAL);
    }
    srv.tcp.calls.hold(me, Held::Accept);
    None
}

/// IO_READ, IO_WRITE, IO_SHUTDOWN, IO_TIMEOUT: a descriptor's read or
/// write (handle `a[0]`, buffer `a[1]`, n `a[2]`) for process `pid`, held
/// for `serve`, with a deadline if the connection has a limit; or its
/// shutdown(handle): our FIN goes after what was written; or
/// timeout(handle, read ticks `a[1]`, write ticks `a[2]`): the
/// connection's limits for the calls held from now on.
pub fn io(srv: &mut Server, pid: Word, op: Word, a: [Word; 3]) -> Option<Word> {
    let [h, buf, n] = a;
    let open = |k: &usize| *k < NTCP && srv.tcp.tcbs[*k].state != State::Free;
    let Some(k) = h.to_usize().filter(open) else { return Some(E_BADF) };
    let t = &mut srv.tcp.tcbs[k];
    let write = match op {
        IO_SHUTDOWN => {
            t.wdone = true;
            return Some(Word::ZERO);
        }
        IO_TIMEOUT => {
            let (read, write) = (buf, n);
            if read < Word::ZERO || write < Word::ZERO {
                return Some(E_INVAL);
            }
            (t.rlimit, t.wlimit) = (read, write);
            return Some(Word::ZERO);
        }
        IO_WRITE if t.wdone => return Some(E_PIPE), // shut down for writing
        IO_WRITE => true,
        _ => false,
    };
    if n < Word::ZERO {
        return Some(E_INVAL);
    }
    if n == Word::ZERO {
        return Some(Word::ZERO); // nothing asked: nothing to wait for
    }
    let Some(me) = index(pid) else { return Some(E_INVAL) };
    let call = if write {
        Held::Write { tcb: k, buf, n, done: Word::ZERO, dead: held::deadline(t.wlimit) }
    } else {
        Held::Read { tcb: k, buf, n, dead: held::deadline(t.rlimit) }
    };
    srv.tcp.calls.hold(me, call);
    None
}

/// NOTE_CLOSED: handle `h` has no descriptor left: close its connection
/// once what was written has gone, and drop what comes for it.
pub fn closed(srv: &mut Server, h: Word) {
    let Some(k) = h.to_usize().filter(|&k| k < NTCP) else { return };
    let t = &mut srv.tcp.tcbs[k];
    t.shut = true;
    t.wdone = true;
    t.rlen = 0;
}

/// NOTE_ENDED: process or thread `pid` has ended: forget its listening
/// port and limit, so its reservation is free at once, its held call,
/// and the connections it was making or had not yet accepted, resetting
/// those the other end knows of.
pub fn ended(srv: &mut Server, pid: Word) {
    let Some(me) = index(pid) else { return };
    srv.tcp.calls.forget(me);
    srv.tcp.ports[me] = ZERO;
    srv.tcp.limits[me] = 0;
    for k in 0..NTCP {
        let t = &srv.tcp.tcbs[k];
        if t.state == State::Free || (t.cpid != Some(me) && t.parent != Some(me)) {
            continue;
        }
        if matches!(t.state, State::SynRcvd | State::Est) {
            rst(srv, k);
        }
        srv.tcp.tcbs[k].state = State::Free;
    }
}

/// A free entry, cleared but for its buffers, which it takes the first
/// time; None if none is free, or the heap cannot grow to give them.
/// Entries are taken lowest first, so those with buffers are always the
/// first few: a free one among them is taken before one without.
fn alloc(srv: &mut Server) -> Option<usize> {
    let k = srv.tcp.tcbs.iter().position(|t| t.state == State::Free)?;
    let buf = match srv.tcp.tcbs[k].buf {
        Some(r) => r,
        None => Ring::take(&mut srv.heap)?,
    };
    srv.tcp.tcbs[k] = Tcb { buf: Some(buf), ..Tcb::FREE };
    Some(k)
}

/// A listener's count on `port`: the entries not `Free` there that are
/// neither the echo service's nor outgoing, so waiting to be accepted,
/// accepted, or closing, until each is free.
fn count(srv: &Server, port: B32) -> usize {
    let on = |t: &&Tcb| t.state != State::Free && t.lport == port && !t.echo && !t.out;
    srv.tcp.tcbs.iter().filter(on).count()
}

/// The entries listeners hold back: each one's limit less its count, at
/// least 0.
fn reserved(srv: &Server) -> usize {
    let mut n = 0;
    for p in (0..NP).filter(|&p| srv.tcp.ports[p] != ZERO) {
        n += srv.tcp.limits[p].saturating_sub(count(srv, srv.tcp.ports[p]));
    }
    n
}

/// The entries that are free.
fn free(srv: &Server) -> usize {
    srv.tcp.tcbs.iter().filter(|t| t.state == State::Free).count()
}

/// A port from `EPHEMERAL` up that no connection or listener has,
/// the search going on from where the last left off (bind(0)'s too);
/// None if every one is taken.
fn port_free(srv: &mut Server) -> Option<B32> {
    for _ in 0..EPHEMERALS {
        let p = srv.ephem;
        srv.ephem = next_port(p);
        let used = srv.tcp.tcbs.iter().any(|t| t.state != State::Free && t.lport == p);
        if !used && !srv.tcp.ports.contains(&p) {
            return Some(p);
        }
    }
    None
}

// --- Serving ----------------------------------------------------------------

/// Before each receive: move what can be moved for each held call, then
/// for each connection send its SYN once ARP has answered, give a
/// connecting process its descriptor, send what waits to be sent, and
/// forget a connection that has finished. Then set the alarm.
///
/// Never inlined: in `Server::serve` its loops over the entries shared
/// that function's registers, and the translator kept their counters on
/// the stack; on its own the 300 KB httpd fetch over loopback took
/// 16,338,529 steps, where inlined it took 16,510,868 (2026-12-12).
#[inline(never)]
pub fn serve(srv: &mut Server) {
    held::serve(srv);
    for k in 0..NTCP {
        step(srv, k);
    }
    srv.rearm();
}

/// `serve`'s work for connection `k`.
fn step(srv: &mut Server, k: usize) {
    let t = &srv.tcp.tcbs[k];
    match t.state {
        State::Free => return,
        State::ArpWait => {
            // Waiting for ARP: has it answered?
            if let Some(mac) = arp::resolve(srv, t.hop) {
                let t = &mut srv.tcp.tcbs[k];
                t.mac = mac;
                t.state = State::SynSent;
                t.tries = 0;
                ttime(t);
                syn(srv, k);
            }
            return;
        }
        _ => {}
    }
    if let Some(p) = t.cpid {
        // A connect waits for it.
        match t.state {
            State::Est => {
                // It is open: fill the descriptor reserved at the call.
                let fd = t.cfd;
                srv.tcp.tcbs[k].cpid = None;
                let r = sys::fill(word(p), fd, k);
                if r < Word::ZERO {
                    rst(srv, k);
                    srv.tcp.tcbs[k].state = State::Free;
                }
                sys::reply(word(p), [r, Word::ZERO, Word::ZERO, Word::ZERO]);
            }
            State::Dead => {
                // It failed: say why, and forget it.
                let e = t.err;
                sys::reply(word(p), [e, Word::ZERO, Word::ZERO, Word::ZERO]);
                srv.tcp.tcbs[k].state = State::Free;
                return;
            }
            _ => return,
        }
    }
    let t = &mut srv.tcp.tcbs[k];
    match t.state {
        State::Dead => {
            if t.shut || t.echo || t.parent.is_some() {
                t.state = State::Free; // dead, and nobody can see it now
            }
        }
        State::Est => {
            if t.echo {
                echo(t);
            }
            push(srv, k); // send what the window takes
            let t = &mut srv.tcp.tcbs[k];
            if t.una != t.nxt || !t.shut || !t.fin_acked {
                return; // something is in flight, or not closed
            }
            if t.fin_rcvd {
                t.state = State::Free; // closed both ways: done
            } else if t.dead.is_none() {
                // Ours is closed: wait a while for the other end's FIN.
                t.dead = Some(Time::later(LINGER));
            }
        }
        _ => {}
    }
}

/// Connection `t` is the echo service's: move what it received to what
/// it sends, and close it once the other end has.
fn echo(t: &mut Tcb) {
    let n = t.rlen.min(TBUF - t.len); // what came, or the room to send it
    if n > 0 {
        frame::copy(t.rx(0, n), t.tx(t.len, n));
        t.len += n;
        t.rx_drop(n);
    }
    if t.fin_rcvd && t.rlen == 0 {
        t.wdone = true; // all of it is on its way back
        t.shut = true;
    }
}

/// The alarm has gone off: answer each held call whose time limit has
/// passed (held.rs); for each connection whose time has come, send
/// again what is in flight, or give up on it after `TRIES`; probe a
/// closed window that stayed closed; forget a closed one that has
/// lingered.
pub fn timers(srv: &mut Server) {
    held::expire(srv, Time::now());
    for k in 0..NTCP {
        let t = &mut srv.tcp.tcbs[k];
        if t.state == State::Free {
            continue;
        }
        let Some(dead) = t.dead else { continue };
        if dead > Time::now() {
            continue;
        }
        t.dead = None;
        if t.state == State::Est && t.una == t.nxt {
            if t.fin_acked {
                t.state = State::Free; // lingered after closing: forget it
            } else {
                t.persist = true; // a closed window stayed closed: probe it
                push(srv, k);
                srv.tcp.tcbs[k].persist = false;
            }
            continue;
        }
        t.tries += 1;
        if t.tries > TRIES {
            match t.state {
                State::SynRcvd => t.state = State::Free, // never finished its handshake
                state => {
                    if state == State::Est {
                        rst(srv, k);
                    }
                    let t = &mut srv.tcp.tcbs[k];
                    t.state = State::Dead;
                    t.err = E_TIMEDOUT;
                }
            }
            continue;
        }
        // Back off: twice as long next time.
        let rto = if t.rto == Word::ZERO { RTO } else { t.rto }; // at most RTOMAX
        t.rto = (rto + rto).min(RTOMAX);
        ttime(t);
        match t.state {
            State::ArpWait => {
                let hop = t.hop; // ask ARP again
                let _ = arp::ask(srv, hop);
            }
            State::Est => goback(srv, k),
            _ => syn(srv, k),
        }
    }
}

// --- Input ------------------------------------------------------------------

/// A TCP segment at `at` in `Frame::RECV`, `n` octets after the IP
/// header: hand it to its connection, start a connection for a
/// listener's SYN, or refuse it.
pub fn input(srv: &mut Server, at: usize, n: usize) {
    let f = Frame::RECV;
    if n < TCPHDR {
        return;
    }
    let src = f.get_n(ISRC, 4);
    if f.sum(at, n, ip::pseudo(src, srv.addr, TCP, n)) != ZERO {
        return; // damaged
    }
    let hl = usize::from(f.get(at + OFF) >> 4) * 4; // the header's length, at most 60
    if hl < TCPHDR || hl > n {
        return;
    }
    let flags = f.get(at + FLAGS);
    let opens = flags & F_SYN != 0; // a SYN may say its MSS and window scale
    let (mss, ws) = if opens { options(at, hl) } else { (MSS_DEFAULT, None) };
    let s = Seg {
        src,
        sport: f.get_n(at + SPORT, 2),
        dport: f.get_n(at + DPORT, 2),
        seq: f.get_n(at + SEQ, 4),
        ack: f.get_n(at + ACK, 4),
        wnd: f.get_n(at + WND, 2),
        mss,
        ws,
        data: at + hl,
        len: n - hl,
        mac: f.get_mac(SRC),
        fin: flags & F_FIN != 0,
        syn: opens,
        rst: flags & F_RST != 0,
        ackf: flags & F_ACK != 0,
    };
    if let Some(k) = find(srv, &s) {
        return arrive(srv, k, &s);
    }
    if s.rst {
        return; // never answer a reset
    }
    if !s.syn || s.ackf {
        return refuse(srv, &s);
    }
    // Past its listener's limit, or with no entry free that another
    // listener does not hold back (entries counted to nobody, as a
    // thread's accepted ones once it listens elsewhere, may have taken
    // some), or for the echo service none that any listener does not, the
    // SYN is dropped, never reset: it will come again, as when no entry is
    // free. A port of 0 is nobody's: `ports` holds 0 for a process that
    // does not listen.
    let who = srv.tcp.ports.iter().position(|&p| p != ZERO && p == s.dport);
    match who {
        Some(w) => {
            // What others hold back: all that is, less this listener's
            // own (limit - n, which `reserved` counts), added to the free
            // count rather than taken from `reserved`, so nothing wraps.
            let (n, limit) = (count(srv, s.dport), srv.tcp.limits[w]);
            if n >= limit || free(srv) + (limit - n) <= reserved(srv) {
                return;
            }
        }
        None if s.dport != ECHO => return refuse(srv, &s), // nobody: the echo service takes port 7
        None if free(srv) <= reserved(srv) => return,
        None => {}
    }
    let Some(k) = alloc(srv) else { return }; // no room now; the SYN will come again
    let t = &mut srv.tcp.tcbs[k];
    t.parent = who;
    t.echo = who.is_none();
    t.lport = s.dport;
    t.raddr = s.src;
    t.rport = s.sport;
    t.mac = s.mac; // answer where it came from
    t.scale(s.ws);
    t.peer_window(s.wnd, true);
    t.mss = s.mss;
    t.rcv = s.seq.wrapping_add(frame::ONE);
    isn(t);
    t.state = State::SynRcvd;
    ttime(t);
    syn(srv, k);
}

/// The MSS and window scale a SYN's options at `at`, its header `hl`
/// long, say: `MSS_DEFAULT` and None if they do not, and an MSS never more
/// than `MSS`, what a frame carries. An option's length and value may lie
/// past the header, as the assembly server read them, but never past
/// octet 137 of the frame (a header of 60 after one of 60), inside its
/// window.
fn options(at: usize, hl: usize) -> (usize, Option<u8>) {
    let f = Frame::RECV;
    let (mut mss, mut ws) = (MSS_DEFAULT, None);
    // at + hl is within the frame (input checked hl against n), and each
    // step on is at most 255: no sum here comes near wrapping.
    let mut o = at + TCPHDR;
    while o < at + hl {
        match f.get(o) {
            0 => break, // the end of them
            1 => o += 1, // no operation
            kind => {
                let len = usize::from(f.get(o + 1));
                if len < 2 {
                    break;
                }
                if kind == 2 && len == 4 {
                    let v = f.get_n(o + 2, 2).to_usize();
                    if v > 0 {
                        mss = v.min(MSS);
                    }
                }
                if kind == 3 && len == 3 {
                    ws = Some(f.get(o + 2)); // an octet: scale() clamps it
                }
                o += len;
            }
        }
    }
    (mss, ws)
}

/// The connection segment `s` belongs to: one whose SYN is out or in.
fn find(srv: &Server, s: &Seg) -> Option<usize> {
    srv.tcp.tcbs.iter().position(|t| {
        !matches!(t.state, State::Free | State::ArpWait)
            && t.lport == s.dport
            && t.rport == s.sport
            && t.raddr == s.src
    })
}

/// Answer segment `s`, which has no connection, with a reset: from where
/// it says we are, or acknowledging all of it.
fn refuse(srv: &mut Server, s: &Seg) {
    let (lport, raddr, rport, mac) = (s.dport, s.src, s.sport, s.mac);
    let mut h = Head { lport, raddr, rport, mac, rcv: ZERO, wnd: ZERO, ws: None };
    if s.ackf {
        send(srv, h, F_RST, s.ack, NO_DATA);
    } else {
        // What it occupies: its data, below a frame's length, and a SYN
        // and a FIN, one each.
        let n = s.len + usize::from(s.syn) + usize::from(s.fin);
        h.rcv = s.seq.wrapping_add(field(n));
        send(srv, h, F_RST | F_ACK, ZERO, NO_DATA);
    }
}

/// Segment `s` is for connection `k`.
fn arrive(srv: &mut Server, k: usize, s: &Seg) {
    let t = &mut srv.tcp.tcbs[k];
    match t.state {
        State::Dead => return,
        State::SynSent => return synsent(srv, k, s),
        _ => {}
    }
    if s.rst {
        // A reset, if it is in order.
        if s.seq != t.rcv {
            return;
        }
        if t.state == State::SynRcvd {
            t.state = State::Free; // never accepted: forget it
        } else {
            die(t, E_RESET);
        }
        return;
    }
    if s.syn {
        // Its SYN again: our answer was lost (or our ACK of its SYN+ACK).
        if t.state == State::SynRcvd {
            syn(srv, k);
        } else {
            ack(srv, k);
        }
        return;
    }
    if !s.ackf {
        return; // after a SYN, every segment has ACK
    }
    if t.state == State::SynRcvd {
        // The end of the handshake.
        if s.ack != t.nxt {
            return refuse(srv, s);
        }
        t.una = s.ack;
        t.state = State::Est;
        t.dead = None;
        t.tries = 0;
        t.peer_window(s.wnd, false);
    } else {
        acked(t, s);
    }
    take(srv, k, s);
}

/// What segment `s` acknowledges of connection `t`'s, and its window.
fn acked(t: &mut Tcb, s: &Seg) {
    let mut n = s.ack.wrapping_sub(t.una).to_usize(); // how much,
    let flight = t.nxt.wrapping_sub(t.una).to_usize(); // of what is in flight
    if n > flight {
        return; // more than was sent: ignore that
    }
    t.peer_window(s.wnd, false);
    if t.wnd == 0 {
        t.tries = 0; // a closed window: probing it is no sign the other end has gone
    } else if t.probe {
        // An open one: a probe it did not take goes again, with what
        // follows it.
        if n == 0 && n != flight {
            t.nxt = t.una;
            t.rt_sent = None;
            if !t.fin_acked {
                t.fin_sent = false;
            }
        }
        t.probe = false;
    }
    if n == 0 {
        return;
    }
    if let Some(sent) = t.rt_sent
        && t.rt_seq.wrapping_sub(t.una).to_usize() <= n
    {
        // The segment timed is acknowledged: a round trip measured, from
        // the low words as the machine's sub gives it, wrapping as it does
        // past the largest word.
        t.rt_sent = None;
        rtt(t, sys::time().wrapping_sub(sent));
    }
    t.una = s.ack;
    // The data in flight: a FIN sent and not acknowledged is counted in
    // `flight`, so it is 1 or more when this takes 1.
    let data = flight - usize::from(t.fin_sent && !t.fin_acked);
    if n > data {
        t.fin_acked = true; // and our FIN
        n = data;
    }
    t.tx_drop(n); // those octets need not be kept
    t.tries = 0;
    t.dead = None;
    if t.una != t.nxt {
        ttime(t); // some is still out
    }
}

/// Take segment `s`'s data, and its FIN, for connection `k`, in order;
/// what came before is dropped, and so is what is out of order. Say what
/// we have.
fn take(srv: &mut Server, k: usize, s: &Seg) {
    let t = &mut srv.tcp.tcbs[k];
    let (mut data, mut len) = (s.data, s.len);
    if len == 0 && !s.fin {
        return; // nothing to take
    }
    if s.seq != t.rcv {
        // Partly again (a probe's octet taken, say): drop what we have.
        let again = t.rcv.wrapping_sub(s.seq).to_usize();
        if again >= len {
            return ack(srv, k); // all of it again, or out of order
        }
        len -= again;
        data += again;
    }
    if !t.fin_rcvd {
        let mut n = len;
        if !t.shut {
            // As much as fits; nobody will read it once shut: drop it all.
            n = n.min(TBUF - t.rlen);
            frame::copy([Frame::RECV.piece(data, n), Piece::NONE], t.rx(t.rlen, n));
            t.rlen += n;
        }
        let mut rcv = t.rcv.wrapping_add(field(n));
        if n == len && s.fin {
            t.fin_rcvd = true; // all of it: its FIN too
            rcv = rcv.wrapping_add(frame::ONE);
        }
        t.rcv = rcv;
    }
    ack(srv, k);
}

/// Segment `s` is for connection `k`, whose SYN is out: it should be the
/// SYN+ACK.
fn synsent(srv: &mut Server, k: usize, s: &Seg) {
    let t = &mut srv.tcp.tcbs[k];
    if !s.ackf {
        return;
    }
    if s.ack != t.nxt {
        if !s.rst {
            refuse(srv, s); // it acknowledges something else
        }
        return;
    }
    if s.rst {
        return die(t, E_REFUSED); // nothing listens there
    }
    if !s.syn {
        return;
    }
    t.rcv = s.seq.wrapping_add(frame::ONE);
    t.una = s.ack;
    t.scale(s.ws); // ours was offered: kept if theirs says so too
    t.peer_window(s.wnd, true);
    t.mss = s.mss;
    t.state = State::Est;
    t.dead = None;
    t.tries = 0;
    ack(srv, k);
}

/// Connection `t` has failed with `e`: its calls get that.
fn die(t: &mut Tcb, e: Word) {
    t.err = e;
    t.state = State::Dead;
    t.dead = None;
}

// --- Output -----------------------------------------------------------------

/// Connection `k`, established: send what waits in its transmit buffer
/// past what is in flight, a segment at a time, as much as the other
/// end's window takes, and its FIN after the last octet once nothing more
/// will be written. A window that is closed with nothing out is waited
/// for: the other end says when it opens, and if that is lost, a probe of
/// one octet after the RTO (`persist`) asks again.
fn push(srv: &mut Server, k: usize) {
    loop {
        let t = &mut srv.tcp.tcbs[k];
        if t.fin_sent {
            return; // everything has gone, the FIN too
        }
        let out = t.nxt.wrapping_sub(t.una).to_usize(); // the octets in flight
        let unsent = t.len - out; // those not yet sent: no FIN is out
        let mut n = unsent.min(t.mss); // no more than a segment,
        let mut wnd = t.wnd;
        if wnd == 0 && out == 0 && unsent != 0 {
            // A closed window, nothing out (a FIN alone needs no room):
            // wait for it to open, and probe it if it has not after a
            // while.
            if !t.persist {
                if t.dead.is_none() {
                    ttime(t);
                }
                return;
            }
            t.probe = true; // the probe
            wnd = 1;
        }
        n = n.min(wnd.saturating_sub(out)); // and the room left in its window
        let fin = t.wdone && n == unsent;
        if fin {
            t.fin_sent = true;
        }
        let total = n + usize::from(fin);
        if total == 0 {
            return; // nothing to send
        }
        if out == 0 {
            ttime(t); // the first out: time it out
        }
        t.nxt = t.una.wrapping_add(field(out + total));
        if t.rt_sent.is_none() {
            t.rt_seq = t.nxt; // time this one's round trip
            t.rt_sent = Some(sys::time());
        }
        data(srv, k, n, out, fin);
    }
}

/// Connection `k`'s oldest octet out was not acknowledged in time: send
/// everything from it again.
fn goback(srv: &mut Server, k: usize) {
    let t = &mut srv.tcp.tcbs[k];
    t.nxt = t.una;
    if !t.fin_acked {
        t.fin_sent = false;
    }
    t.rt_sent = None; // nothing sent again is timed
    t.probe = false;
    push(srv, k);
}

/// Send connection `k` a segment of `n` octets from its transmit buffer,
/// `out` past the oldest not acknowledged, and its FIN with `fin`.
fn data(srv: &mut Server, k: usize, n: usize, out: usize, fin: bool) {
    let t = &srv.tcp.tcbs[k];
    let flags = F_ACK | if fin { F_FIN } else { 0 } | if n > 0 { F_PSH } else { 0 };
    let seq = t.una.wrapping_add(field(out));
    send(srv, t.head(false), flags, seq, t.tx(out, n));
}

/// The segment of connection `t` timed took `r` ticks there and back:
/// update its smoothed round trip and variance, and its RTO from them
/// (RFC 6298). Each division is the machine's `div` on a word, rounded
/// toward 0, as the assembly server's was.
fn rtt(t: &mut Tcb, r: Word) {
    // Taken as 0 to RTTMAX: srtt and rttvar then stay in 0 to RTTMAX, and
    // every sum below in a word. Only a clock read wrong, or a round trip
    // of days, is cut.
    let r = within(r, Word::ZERO, RTTMAX);
    let (two, three, four, seven, eight) =
        (Word::new(2), Word::new(3), Word::new(4), Word::new(7), Word::new(8));
    if t.srtt == Word::ZERO {
        t.srtt = r; // the first: variance half of it
        t.rttvar = r / two;
    } else {
        // Variance: 3/4 of it and 1/4 of how far this was off; the round
        // trip: 7/8 of it and 1/8 of this one.
        t.rttvar = ((t.srtt - r).abs() + three * t.rttvar) / four;
        t.srtt = (seven * t.srtt + r) / eight;
    }
    // Time out after it and four times its variance.
    t.rto = within(t.srtt + four * t.rttvar, RTOMIN, RTOMAX);
}

/// `x`, or `lo` below it, or `hi` above it: `Ord::clamp` spelled out, as
/// core's is a call over a word at opt-level z (tests/test_ipd_calls.py).
#[inline(always)]
fn within(x: Word, lo: Word, hi: Word) -> Word {
    if x < lo {
        lo
    } else if x > hi {
        hi
    } else {
        x
    }
}

/// Send connection `k` its SYN, or SYN+ACK if it answers one.
fn syn(srv: &mut Server, k: usize) {
    let t = &srv.tcp.tcbs[k];
    let flags = if t.state == State::SynRcvd { F_SYN | F_ACK } else { F_SYN };
    send(srv, t.head(true), flags, t.una, NO_DATA);
}

/// Send connection `k` a bare ACK.
pub fn ack(srv: &mut Server, k: usize) {
    let t = &srv.tcp.tcbs[k];
    send(srv, t.head(false), F_ACK, t.nxt, NO_DATA);
}

/// Reset connection `k`.
fn rst(srv: &mut Server, k: usize) {
    let t = &srv.tcp.tcbs[k];
    send(srv, t.head(false), F_RST | F_ACK, t.nxt, NO_DATA);
}

/// No data: a segment of flags alone.
const NO_DATA: [Piece; 2] = [Piece::NONE; 2];

/// Send a segment as `h` says: `flags`, sequence number `seq`, the data in
/// `data`'s pieces, acknowledging `h.rcv` if the flags have ACK, and
/// with the MSS option if they have SYN, and the window scale `h.ws` if it
/// has one. How the send went is not looked at: what is lost is sent
/// again.
fn send(srv: &mut Server, h: Head, flags: u8, seq: B32, data: [Piece; 2]) {
    let f = Frame::SEND;
    let t = IHDR; // the TCP header
    let syn = flags & F_SYN != 0;
    let ws = if syn { h.ws } else { None };
    let hl = TCPHDR + if syn { 4 } else { 0 } + if ws.is_some() { 4 } else { 0 };
    f.put_n(t + SPORT, h.lport, 2);
    f.put_n(t + DPORT, h.rport, 2);
    f.put_n(t + SEQ, seq, 4);
    f.put_n(t + ACK, if flags & F_ACK != 0 { h.rcv } else { ZERO }, 4);
    f.put(t + OFF, (hl as u8 / 4) << 4); // hl is 20 to 28
    f.put(t + FLAGS, flags);
    f.put_n(t + WND, h.wnd, 2); // the window: the room to receive
    f.put_n(t + CSUM, ZERO, 2);
    f.put_n(t + URG, ZERO, 2);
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
    let n = data[0].len() + data[1].len();
    frame::copy(data, [f.piece(t + hl, n), Piece::NONE]);
    let len = hl + n;
    let sum = f.sum(t, len, ip::pseudo(srv.addr, h.raddr, TCP, len));
    f.put_n(t + CSUM, sum, 2);
    let _ = ip::send(srv, h.mac, h.raddr, TCP, len);
}

/// Give connection `t` its first sequence number, from the clock: its
/// SYN's.
fn isn(t: &mut Tcb) {
    t.una = B32::wrapping_from_word(sys::time()); // the clock modulo 2^32
    t.nxt = t.una.wrapping_add(frame::ONE);
}

/// Connection `t` sends again its RTO from now.
fn ttime(t: &mut Tcb) {
    t.dead = Some(Time::later(if t.rto == Word::ZERO { RTO } else { t.rto }));
}
