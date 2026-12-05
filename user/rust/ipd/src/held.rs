//! Held calls on connections, one per calling thread at most (the
//! caller's number, `m.from`, is its slot, and each thread of a process
//! has its own), as a thread waits in one call at a time: a read, a write
//! or an accept, as the assembly server's ip_thold and ip_tserve kept and
//! served them. `serve`, before each receive, moves what it can for each
//! and answers those that are done.
//! A failed read takes nothing, and a failed write says how much went in
//! before, or E_FAULT when none did.
//!
//! A read or write on a connection with a time limit (IO_TIMEOUT,
//! `Tcb::rlimit` and `wlimit`) carries its deadline: set when it is held,
//! and for a write again each time some of it goes in. The deadlines join
//! the connections' times for ipd's one alarm (`Calls::earliest`, through
//! `Tcp::earliest`), and `expire`, when it goes off, answers those whose
//! time has come. A call without a limit has no deadline, and sets no
//! alarm.

use crate::layout::*;
use crate::tcp::{self, NTCP, State, TBUF};
use crate::{NP, Server, Time, earliest, sys};

/// A held call: on which connection, the caller's buffer and its n; and,
/// writing, how much has gone in so far; and when it times out, if it
/// can.
#[derive(Clone, Copy)]
pub enum Held {
    Read { tcb: usize, buf: i64, n: i64, dead: Option<Time> },
    Write { tcb: usize, buf: i64, n: i64, done: i64, dead: Option<Time> },
    Accept,
}

impl Held {
    /// When it times out, if it can.
    fn dead(&self) -> Option<Time> {
        match *self {
            Held::Read { dead, .. } | Held::Write { dead, .. } => dead,
            Held::Accept => None,
        }
    }
}

/// The deadline of a call held now on a connection whose limit is
/// `limit` ticks: None for 0, no limit.
pub fn deadline(limit: i64) -> Option<Time> {
    if limit > 0 { Some(Time::later(limit)) } else { None }
}

/// Each thread's held call, by its number, and how many are held.
pub struct Calls {
    table: &'static mut [Option<Held>; NP],
    held: usize,
}

impl Calls {
    /// With `table` all None.
    pub fn new(table: &'static mut [Option<Held>; NP]) -> Calls {
        Calls { table, held: 0 }
    }

    /// Hold process `p`'s call, in place of any it held.
    pub fn hold(&mut self, p: usize, call: Held) {
        if self.table[p].replace(call).is_none() {
            self.held += 1;
        }
    }

    /// Process `p` holds no call now.
    pub fn forget(&mut self, p: usize) {
        if self.table[p].take().is_some() {
            self.held -= 1;
        }
    }

    /// The earliest time a held call times out. The look stops at the
    /// last held, as `serve`'s does.
    pub fn earliest(&self) -> Option<Time> {
        let (mut first, mut left) = (None, self.held);
        for call in self.table.iter() {
            if left == 0 {
                break;
            }
            let Some(call) = call else { continue };
            left -= 1;
            first = earliest(first, call.dead());
        }
        first
    }
}

/// Move what can be moved for each held call, in the order of the
/// callers' numbers, and answer those that are done. The look stops at
/// the last held, so a few calls do not cost a look at every process.
pub fn serve(srv: &mut Server) {
    let mut left = srv.tcp.calls.held;
    for p in 0..NP {
        if left == 0 {
            break;
        }
        let Some(call) = srv.tcp.calls.table[p] else { continue };
        left -= 1;
        match call {
            Held::Read { tcb, buf, n, .. } => read(srv, p, tcb, buf, n),
            Held::Write { tcb, buf, n, done, .. } => write(srv, p, tcb, buf, n, done),
            Held::Accept => accept(srv, p),
        }
    }
}

/// The alarm has gone off: answer each held read or write whose deadline
/// is `now` or before: a read with E_TIMEDOUT, taking nothing; a write
/// with how much went in, or E_TIMEDOUT when none did. The connection
/// stays as it is.
pub fn expire(srv: &mut Server, now: Time) {
    let mut left = srv.tcp.calls.held;
    for p in 0..NP {
        if left == 0 {
            break;
        }
        let Some(call) = srv.tcp.calls.table[p] else { continue };
        left -= 1;
        if !call.dead().is_some_and(|dead| dead <= now) {
            continue;
        }
        let r = match call {
            Held::Write { done, .. } if done != 0 => done,
            _ => E_TIMEDOUT,
        };
        answer(srv, p, r);
    }
}

/// Answer process `p`'s held call with `r`.
fn answer(srv: &mut Server, p: usize, r: i64) {
    srv.tcp.calls.forget(p);
    sys::reply(p as i64, [r, 0, 0, 0]);
}

/// Process `p`'s read of `n` octets (n > 0) into `buf` from connection
/// `k`: data, or the end, or what went wrong, or nothing yet.
fn read(srv: &mut Server, p: usize, k: usize, buf: i64, n: i64) {
    let t = &srv.tcp.tcbs[k];
    if t.rlen == 0 {
        if t.fin_rcvd {
            answer(srv, p, 0);
        } else if t.state == State::Dead {
            answer(srv, p, t.err);
        }
        return;
    }
    let n = (t.rlen as i64).min(n) as usize; // what it holds, or n (a word)
    // A copy for each piece of the ring. A failed read takes nothing: the
    // octets stay for the next one.
    let [a, b] = t.rx(0, n);
    let failed =
        |at: i64, (from, n): tcp::Piece| n > 0 && sys::copyout(p as i64, from, at, n) != 0;
    if failed(buf, a) || failed(buf.wrapping_add(a.1 as i64), b) {
        return answer(srv, p, E_FAULT);
    }
    // The answer is the commit point: nothing else runs in this server
    // between the copy and it, and a reader killed before it arrives did
    // not read.
    srv.tcp.calls.forget(p);
    if sys::reply(p as i64, [n as i64, 0, 0, 0]) != 0 {
        return;
    }
    // Taken only now, so the window the ACK offers counts only what was
    // read.
    let t = &mut srv.tcp.tcbs[k];
    t.rx_drop(n);
    if t.state == State::Est && !t.fin_rcvd {
        tcp::ack(srv, k); // tell the other end there is room
    }
}

/// Process `p`'s write of `n` octets from `buf` to connection `k`, `done`
/// of them in: room for some of the rest.
fn write(srv: &mut Server, p: usize, k: usize, buf: i64, n: i64, done: i64) {
    let t = &mut srv.tcp.tcbs[k];
    if t.state == State::Dead {
        // Reset or timed out: say how much went in, as the other end may
        // have had some; the next call finds the connection dead, with
        // none in.
        let r = if done != 0 { done } else { t.err };
        return answer(srv, p, r);
    }
    let room = TBUF - t.len;
    if room == 0 {
        return; // held as it was, its deadline too
    }
    let m = (n - done).min(room as i64) as usize; // the room, or the rest
    // A copy for each piece of the ring; the part is queued once both are
    // in.
    let [a, b] = t.tx(t.len, m);
    let from = buf.wrapping_add(done);
    let failed =
        |from: i64, (to, n): tcp::Piece| n > 0 && sys::copyin(p as i64, from, to, n) != 0;
    if failed(from, a) || failed(from.wrapping_add(a.1 as i64), b) {
        // What went in before is queued and goes, so say how much, or
        // E_FAULT when none did.
        return answer(srv, p, if done != 0 { done } else { E_FAULT });
    }
    t.len += m;
    let done = done + m as i64;
    if done == n {
        return answer(srv, p, n); // all of it
    }
    // Some went in: the wait starts again, at the connection's limit as
    // it is now.
    let dead = deadline(t.wlimit);
    srv.tcp.calls.hold(p, Held::Write { tcb: k, buf, n, done, dead });
}

/// Process `p`'s accept: a connection established for it, not yet
/// accepted, gets a descriptor.
fn accept(srv: &mut Server, p: usize) {
    let mine = |k: &usize| {
        let t = &srv.tcp.tcbs[*k];
        t.parent == Some(p) && t.state == State::Est
    };
    let Some(k) = (0..NTCP).find(mine) else { return };
    // A descriptor first: with none free (E_MFILE) it stays queued,
    // unreset, for an accept that can take it.
    let fd = sys::reserve(p as i64);
    if fd < 0 {
        return answer(srv, p, fd);
    }
    let r = sys::fill(p as i64, fd, k);
    if r < 0 {
        return answer(srv, p, r); // the caller has ended: queued for tcp::ended
    }
    let t = &mut srv.tcp.tcbs[k];
    t.parent = None;
    let (raddr, rport) = (t.raddr as i64, t.rport as i64);
    srv.tcp.calls.forget(p);
    sys::reply(p as i64, [r, raddr, rport, 0]);
}
