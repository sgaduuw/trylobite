//! UDP: a process binds one port (IP_BIND), sends from it (IP_SEND) and
//! receives what comes to it (IP_RECEIVE), as the assembly server's
//! ip_bind, ip_usend, ip_urecv, ip_udp, ip_keep, ip_uecho and ip_uout
//! did.
//!
//! A datagram for a process with no receive waiting is kept in one of
//! `SLOTS` slots in window 2 and given to its next receive, oldest first;
//! one that finds no free slot is dropped, as UDP allows, and so is one
//! carrying more than DATAGRAM_MAX, never cut short. A datagram to port 7
//! that no process has bound is sent straight back: the echo service. A
//! send to a host whose Ethernet address is not known waits for ARP; one
//! such send waits at a time. A datagram to 255.255.255.255 goes to every
//! host on the wire, with no ARP, and one to 255.255.255.255 comes to its
//! port as if to our own address, as DHCP needs (sbin/dhcp).
//!
//! A client's datagram, both ways, is the other end's address and port (4
//! and 2 octets), then the data. The ports, waiting receives and their
//! time limits are a table of NPROC entries in the server's heap, one per
//! process, by its number.

use crate::frame::{Frame, Mac, ONE, SRC, ZERO, field};
use crate::ip::{self, EVERYONE, IHDR, ISRC, UDP};
use crate::layout::index::{DATAGRAM_MAX, PAGE};
use crate::layout::word::{E_BUSY, E_FAULT, E_INVAL, E_NOROUTE, E_TIMEDOUT};
use crate::sys::word;
use crate::{NP, Server, Time, arp, earliest, index, sys};
use trynum::{B32, Word};

/// A UDP header, from its start, and the data after it.
const SPORT: usize = 0;
const DPORT: usize = 2;
const ULEN: usize = 4;
const UCSUM: usize = 6;
const UDATA: usize = 8;
/// What a client's datagram has before its data: an address and a port.
const PEER: usize = 6;
/// Where `Frame::SEND` holds a client's datagram, so that its data is
/// where the UDP header's data goes.
const CLIENT: usize = IHDR + UDATA - PEER;
/// The most a client's datagram holds.
const MOST: usize = DATAGRAM_MAX + PEER;

/// The echo service's port, UDP's and TCP's; bind(0) and a connect choose
/// a port from `EPHEMERAL` up, below `PORTS`.
pub const ECHO: B32 = B32::from_u32(7);
pub const EPHEMERAL: B32 = B32::from_u32(49_152);
pub const PORTS: B32 = B32::from_u32(65_536);
/// How many ports a search from `EPHEMERAL` has to try.
pub const EPHEMERALS: usize = PORTS.to_usize() - EPHEMERAL.to_usize();

/// The port `p` the search tries after `p`: on up, below `PORTS`, and
/// round to `EPHEMERAL` again.
pub fn next_port(p: B32) -> B32 {
    let next = p.wrapping_add(ONE);
    if next < PORTS { next } else { EPHEMERAL }
}

/// Datagrams kept for later receives, each in `SLOT` trytes of window 2,
/// from its first tryte, so that each starts a word.
const SLOTS: usize = 10;
const SLOT: usize = 1602;
const KEPT: Frame = Frame::KEPT;
const _: () = assert!(SLOT % 3 == 0 && MOST <= SLOT, "a slot holds a datagram from a word");
const _: () = assert!(SLOTS * SLOT <= PAGE, "window 2 holds every slot");
const _: () = assert!(CLIENT + MOST <= PAGE, "Frame::SEND holds a client's datagram");

/// A process's port (0 for none) and the receive it waits in.
#[derive(Clone, Copy)]
pub struct Proc {
    port: B32,
    recv: Option<Recv>,
}

impl Proc {
    pub const NONE: Proc = Proc { port: ZERO, recv: None };
}

/// A receive held until a datagram comes: the caller's buffer, which any
/// datagram fits, and when it runs out of time (None: never).
#[derive(Clone, Copy)]
struct Recv {
    buf: Word,
    dead: Option<Time>,
}

/// A kept datagram: whose (None: the slot is free), how long, and its
/// number, the oldest's the least: a count of the datagrams kept, which
/// wraps, as the u32 it was, after 2^32 of them.
#[derive(Clone, Copy)]
struct Slot {
    owner: Option<usize>,
    len: usize,
    seq: usize,
}

/// The send that waits for ARP: whose, its buffer and length, the hop
/// asked about and when it gives up.
#[derive(Clone, Copy)]
struct Waiting {
    pid: usize,
    buf: Word,
    n: usize,
    hop: B32,
    dead: Time,
}

pub struct Udp {
    procs: &'static mut [Proc; NP],
    held: usize, // receives waiting: those with a recv
    slots: [Slot; SLOTS],
    next: usize, // the next kept datagram's number
    send: Option<Waiting>,
}

impl Udp {
    /// With `procs` the table, each entry `Proc::NONE`.
    pub fn new(procs: &'static mut [Proc; NP]) -> Udp {
        let free = Slot { owner: None, len: 0, seq: 0 };
        Udp { procs, held: 0, slots: [free; SLOTS], next: 0, send: None }
    }

    /// Whose port `port` is; port 0 is nobody's.
    fn owner(&self, port: B32) -> Option<usize> {
        if port == ZERO {
            return None;
        }
        self.procs.iter().position(|p| p.port == port)
    }

    /// The receive process `p` waits in, which waits no more.
    fn take(&mut self, p: usize) -> Option<Recv> {
        let r = self.procs[p].recv.take();
        if r.is_some() {
            self.held -= 1;
        }
        r
    }

    /// Process `p` has no port now, no receive waiting, and nothing kept.
    fn unbind(&mut self, p: usize) {
        self.procs[p].port = ZERO;
        self.take(p);
        for s in self.slots.iter_mut().filter(|s| s.owner == Some(p)) {
            s.owner = None;
        }
    }

    /// The slot of the oldest datagram kept for process `p`.
    fn oldest(&self, p: usize) -> Option<usize> {
        let mut best: Option<usize> = None;
        for (k, s) in self.slots.iter().enumerate() {
            if s.owner == Some(p) && best.is_none_or(|b| s.seq < self.slots[b].seq) {
                best = Some(k);
            }
        }
        best
    }

    /// The earliest time anything here waits for: the send's ARP wait and
    /// each receive's time limit.
    pub fn earliest(&self) -> Option<Time> {
        let mut first = self.send.map(|w| w.dead);
        if self.held > 0 {
            for p in self.procs.iter() {
                first = earliest(first, p.recv.and_then(|r| r.dead));
            }
        }
        first
    }
}

/// IP_BIND: bind(port) for process `pid`: give it `port`, or with 0 a free
/// one, in place of any it had.
pub fn bind(srv: &mut Server, pid: Word, port: Word) -> Word {
    let Some(me) = index(pid) else { return E_INVAL };
    let Some(port) = B32::from_word(port).filter(|&p| p < PORTS) else {
        return E_INVAL;
    };
    let port = if port == ZERO {
        match free(srv) {
            Some(p) => p,
            None => return E_BUSY, // every one is taken
        }
    } else {
        match srv.udp.owner(port) {
            Some(o) if o != me => return E_BUSY,
            _ => port,
        }
    };
    srv.udp.unbind(me); // its old port, and what came to it
    srv.udp.procs[me].port = port;
    Word::from(port)
}

/// A port from `EPHEMERAL` up that nobody has, the search going on from
/// where the last left off; None if every one is taken.
fn free(srv: &mut Server) -> Option<B32> {
    for _ in 0..EPHEMERALS {
        let p = srv.ephem;
        srv.ephem = next_port(p);
        if srv.udp.owner(p).is_none() {
            return Some(p);
        }
    }
    None
}

/// IP_SEND: send(buffer `a[0]`, n `a[1]`) for process `pid`. The answer
/// now, or None while it waits for ARP.
pub fn send(srv: &mut Server, pid: Word, a: [Word; 3]) -> Option<Word> {
    let [buf, n, _] = a;
    let Some(me) = index(pid) else { return Some(E_INVAL) };
    let port = srv.udp.procs[me].port;
    let n = n.to_usize().filter(|&n| n >= PEER && n <= MOST);
    let (Some(n), false) = (n, port == ZERO) else {
        return Some(E_INVAL); // no port to send from, or n out of range
    };
    if copyin(me, buf, n) != Word::ZERO {
        return Some(E_FAULT);
    }
    // The address the client gave, as trytes: one of 32 bits, not 0.
    let Some(dst) = B32::from_word(address()).filter(|&d| d != ZERO) else {
        return Some(E_INVAL);
    };
    if dst == EVERYONE {
        return Some(out(srv, Mac::BROADCAST, port, n)); // no hop to ask ARP for
    }
    let Some(hop) = ip::route(srv, dst) else { return Some(E_NOROUTE) };
    if let Some(mac) = arp::resolve(srv, hop) {
        return Some(out(srv, mac, port, n));
    }
    if srv.udp.send.is_some() {
        return Some(E_BUSY); // one may wait for ARP
    }
    if let Err(e) = arp::ask(srv, hop) {
        return Some(e);
    }
    srv.udp.send = Some(Waiting { pid: me, buf, n, hop, dead: Time::later(arp::WAIT) });
    srv.rearm();
    None
}

/// Before each receive: if the send waiting for ARP has its answer, send
/// it now, from the caller's buffer again, as `Frame::SEND` has been used
/// since.
pub fn ready(srv: &mut Server) {
    let Some(w) = srv.udp.send else { return };
    let Some(mac) = arp::resolve(srv, w.hop) else { return };
    srv.udp.send = None;
    let r = if copyin(w.pid, w.buf, w.n) != Word::ZERO {
        E_FAULT
    } else {
        let port = srv.udp.procs[w.pid].port;
        out(srv, mac, port, w.n)
    };
    srv.rearm();
    sys::reply(word(w.pid), [r, Word::ZERO, Word::ZERO, Word::ZERO]);
}

/// Copy process `p`'s datagram at `buf`, `n` octets, to `Frame::SEND`'s
/// `CLIENT`: 0, or how it failed.
fn copyin(p: usize, buf: Word, n: usize) -> Word {
    sys::copyin(word(p), buf, Frame::SEND.piece(CLIENT, n))
}

/// The address of the client's datagram at `Frame::SEND`'s `CLIENT`, as
/// the client gave it: trytes, read as the assembly server read them
/// (`sys::tgetn`), not octets.
fn address() -> Word {
    Frame::SEND.tget_n(CLIENT, 4)
}

/// Send the client's datagram at `Frame::SEND`'s `CLIENT`, `n` octets,
/// from port `sport` to Ethernet address `to`: 0, or what the send said
/// when it failed. The address is the one `send` checked, read again,
/// modulo 2^32 as the assembly server cut it (the client's buffer, read
/// again after ARP, may hold another); the port is not checked, and goes
/// out as the assembly server's ip_uout wrote it (`Frame::tput_n`).
fn out(srv: &mut Server, to: Mac, sport: B32, n: usize) -> Word {
    let f = Frame::SEND;
    let dst = B32::wrapping_from_word(address()); // read before the header covers them
    // Two trytes: |dport| < 2^22, written back as the signed value it is.
    let dport = B32::wrapping_from_word(f.tget_n(CLIENT + 4, 2));
    let len = n - PEER + UDATA; // the UDP length: n is PEER or more
    f.put_n(IHDR + SPORT, sport, 2);
    f.tput_n(IHDR + DPORT, dport, 2);
    f.put_n(IHDR + ULEN, field(len), 2);
    f.put_n(IHDR + UCSUM, ZERO, 2);
    let sum = f.sum(IHDR, len, ip::pseudo(srv.addr, dst, UDP, len));
    let sum = if sum == ZERO { NO_SUM } else { sum }; // 0 would say there is none
    f.put_n(IHDR + UCSUM, sum, 2);
    match ip::send(srv, to, dst, UDP, len) {
        Ok(()) => Word::ZERO,
        Err(e) => e,
    }
}

/// A sum of 0 sent as its other form, all ones: 0 says there is none.
const NO_SUM: B32 = B32::from_u32(0xffff);

/// IP_RECEIVE: receive(buffer `a[0]`, size `a[1]`, wait `a[2]`) for
/// process `pid`. The answer now, or None while it waits.
pub fn receive(srv: &mut Server, pid: Word, a: [Word; 3]) -> Option<Word> {
    let [buf, size, wait] = a;
    let Some(me) = index(pid) else { return Some(E_INVAL) };
    let u = &mut srv.udp;
    // Room for any datagram, so that none is too long to give.
    if u.procs[me].port == ZERO || size < word(MOST) || wait < Word::ZERO {
        return Some(E_INVAL);
    }
    if let Some(k) = u.oldest(me) {
        let len = u.slots[k].len;
        if sys::copyout(pid, KEPT.piece(k * SLOT, len), buf) != Word::ZERO {
            return Some(E_FAULT); // not given: kept for the next receive
        }
        u.slots[k].owner = None;
        return Some(word(len));
    }
    let dead = if wait == Word::ZERO { None } else { Some(Time::later(wait)) };
    if u.procs[me].recv.replace(Recv { buf, dead }).is_none() {
        u.held += 1;
    }
    srv.rearm();
    None
}

/// A UDP datagram at `at` in `Frame::RECV`, `n` octets after the IP
/// header, to address `dst` (ours, or everyone): give it to the receive
/// waiting on its port, or keep it for the next; to port 7 with nobody on
/// it, send it back.
pub fn input(srv: &mut Server, at: usize, n: usize, dst: B32) {
    let f = Frame::RECV;
    if n < UDATA {
        return;
    }
    let len = f.get_n(at + ULEN, 2).to_usize(); // the UDP length
    // Past DATAGRAM_MAX it is dropped, never cut short.
    if len < UDATA || len > n || len > UDATA + DATAGRAM_MAX {
        return;
    }
    let src = f.get_n(ISRC, 4); // who sent it
    if f.get_n(at + UCSUM, 2) != ZERO && f.sum(at, len, ip::pseudo(src, dst, UDP, len)) != ZERO {
        return; // damaged; a checksum of 0 says it was sent without one
    }
    let dport = f.get_n(at + DPORT, 2);
    let sport = f.get_n(at + SPORT, 2);
    // As a client sees it: the sender's address and port, then the data.
    let d = at + UDATA - PEER;
    f.put_n(d, src, 4);
    f.put_n(d + 4, sport, 2);
    let len = len - UDATA + PEER;
    match srv.udp.owner(dport) {
        Some(p) => deliver(srv, p, d, len),
        None => echo(srv, d, len, dport, dst),
    }
}

/// Give process `p` the client's datagram at `d` in `Frame::RECV`, `len`
/// octets, if a receive waits; keep it if none does, or if the copy fails.
fn deliver(srv: &mut Server, p: usize, d: usize, len: usize) {
    if let Some(r) = srv.udp.take(p) {
        let given = sys::copyout(word(p), Frame::RECV.piece(d, len), r.buf) == Word::ZERO;
        let answer = if given { word(len) } else { E_FAULT };
        sys::reply(word(p), [answer, Word::ZERO, Word::ZERO, Word::ZERO]);
        srv.rearm(); // its time limit is gone
        if given {
            return;
        }
    }
    keep(&mut srv.udp, p, d, len);
}

/// Keep the client's datagram at `d` in `Frame::RECV`, `len` octets, for
/// process `p`'s next receive, in a free slot; with none free it is
/// dropped.
fn keep(u: &mut Udp, p: usize, d: usize, len: usize) {
    let Some(k) = u.slots.iter().position(|s| s.owner.is_none()) else { return };
    u.slots[k] = Slot { owner: Some(p), len, seq: u.next };
    u.next = u.next.wrapping_add(1);
    KEPT.copy(k * SLOT, Frame::RECV, d, len);
}

/// The echo service: send the client's datagram at `d` in `Frame::RECV`,
/// `len` octets, for `port`, back where it came from, if `port` is 7 and
/// it came to our own address, not to everyone: no storms.
fn echo(srv: &mut Server, d: usize, len: usize, port: B32, dst: B32) {
    if port != ECHO || dst != srv.addr {
        return;
    }
    Frame::SEND.copy(CLIENT, Frame::RECV, d, len);
    let to = Frame::RECV.get_mac(SRC);
    let _ = out(srv, to, ECHO, len);
}

/// The alarm: fail each receive whose time is up at `now`.
pub fn expire(srv: &mut Server, now: Time) {
    let u = &mut srv.udp;
    if u.held == 0 {
        return; // no receive waits: no need to look
    }
    for p in 0..NP {
        if let Some(Recv { dead: Some(t), .. }) = u.procs[p].recv
            && t <= now
        {
            u.take(p);
            sys::reply(word(p), [E_TIMEDOUT, Word::ZERO, Word::ZERO, Word::ZERO]);
        }
    }
}

/// The alarm: fail the send waiting for ARP if its time is up at `now`:
/// ARP never answered.
pub fn expire_send(srv: &mut Server, now: Time) {
    if let Some(w) = srv.udp.send
        && w.dead <= now
    {
        srv.udp.send = None;
        sys::reply(word(w.pid), [E_TIMEDOUT, Word::ZERO, Word::ZERO, Word::ZERO]);
    }
}

/// Process `pid` has ended: its port, receive, kept datagrams and any send
/// waiting for ARP go with it.
pub fn ended(srv: &mut Server, pid: Word) {
    let Some(p) = index(pid) else { return };
    srv.udp.unbind(p);
    if srv.udp.send.is_some_and(|w| w.pid == p) {
        srv.udp.send = None;
    }
}
