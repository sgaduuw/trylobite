// Held calls on connections, one per calling thread at most (the
// caller's number, the message's sender, is its slot, and each thread of
// a process has its own), as a thread waits in one call at a time: a
// read, a write or an accept, as the assembly server's ip_thold and
// ip_tserve kept and served them. `serve`, before each receive, moves
// what it can for each read and write and answers those that are done;
// an accept is answered from tcp::step, which looks at each connection
// before each receive anyway, when it finds one queued for the caller.
// Looking for one here cost a walk of every connection for each accept
// held, before every receive (#234). A failed read takes nothing, and a
// failed write says how much went in before, or E_FAULT when none did.
//
// A read or write on a connection with a time limit (IO_TIMEOUT, the
// Tcb's rlimit and wlimit) carries its deadline: set when it is held,
// and for a write again each time some of it goes in. The deadlines join
// the connections' times for ipd's one alarm (Calls::earliest, through
// Tcp::earliest), and `expire`, when it goes off, answers those whose
// time has come. A call without a limit has no deadline, and sets no
// alarm.
//
// The table itself, and which call is due when, are calls.tst, which
// needs no kernel and so is tested in tests.tst; this is what moves the
// calls' octets and answers them. As every module here: what the Rust
// held as B32 is octets::u32::U32, a usize is a Word, and a function on
// the server takes `inout srv: Server`.

pub mod calls;

use frame::Piece;
use frame::TBUF;
use held::calls::Held;
use layout::E_BADF;
use layout::E_FAULT;
use tcp::tcb::State;
use Server;
use Time;
use sys;
use tcp;

// The deadline of a call held now on a connection whose limit is
// `limit` ticks: None for 0, no limit.
pub fn deadline(limit: Word) -> Option[Time] {
    if limit > 0 { Some(Time::later(limit)) } else { None }
}

// Move what can be moved for each held call, in the order of the
// callers' numbers, and answer those that are done. It goes through the
// numbers of those that hold one (Calls.pids), so a few calls cost a few
// looks whatever the callers' numbers are.
pub fn serve(inout srv: Server) {
    let mut i = 0;
    while i < srv.tcp.calls.held {
        let p = srv.tcp.calls.pids[i];
        // A copy: what it moves may answer the call and so clear its slot.
        let slot = srv.tcp.calls.table[p];
        if let Some(call) = slot {
            match call {
                Held::Read { tcb, buf, n, .. } => read(inout srv, p, tcb, buf, n),
                Held::Write { tcb, buf, n, done, .. } => write(inout srv, p, tcb, buf, n, done),
                Held::Accept => {} // tcp::step's, by the connection
            }
        }
        i = srv.tcp.calls.after(i, p);
    }
}

// The alarm has gone off: answer each held read or write whose deadline
// is `now` or before (Held::expiry). The connection stays as it is.
pub fn expire(inout srv: Server, now: Time) {
    let mut i = 0;
    while i < srv.tcp.calls.held {
        let p = srv.tcp.calls.pids[i];
        let slot = srv.tcp.calls.table[p];
        if let Some(call) = slot {
            if let Some(r) = call.expiry(now) {
                answer(inout srv, p, r);
            }
        }
        i = srv.tcp.calls.after(i, p);
    }
}

// Connection `k`'s last descriptor has closed, by another thread than
// those that wait in a read or write on it: answer them, a write with how
// much went in, or E_BADF. The entry is freed with nobody else told, and a
// call still held would go on with the next connection to get it.
pub fn closed(inout srv: Server, k: Word) {
    let mut i = 0;
    while i < srv.tcp.calls.held {
        let p = srv.tcp.calls.pids[i];
        let slot = srv.tcp.calls.table[p];
        if let Some(call) = slot {
            match call {
                Held::Read { tcb, .. } => {
                    if tcb == k {
                        answer(inout srv, p, E_BADF);
                    }
                }
                Held::Write { tcb, done, .. } => {
                    if tcb == k {
                        answer(inout srv, p, if done != 0 { done } else { E_BADF });
                    }
                }
                Held::Accept => {}
            }
        }
        i = srv.tcp.calls.after(i, p);
    }
}

// Answer process `p`'s held call with `r`.
fn answer(inout srv: Server, p: Word, r: Word) {
    srv.tcp.calls.forget(p);
    sys::reply(p, [r, 0, 0, 0]);
}

// Whether copying `piece` to process `p`'s `at` failed; nothing to copy
// never does. The kernel refuses an address the process does not have,
// a negative one that a buffer's end wrapped to included.
fn failed_out(p: Word, at: Word, piece: Piece) -> bool {
    piece.len() > 0 && sys::copyout(p, piece, at) != 0
}

// ... and copying from process `p`'s `src` to `to`.
fn failed_in(p: Word, src: Word, to: Piece) -> bool {
    to.len() > 0 && sys::copyin(p, src, to) != 0
}

// Process `p`'s read of `n` octets (n > 0) into `buf` from connection
// `k`: data, or the end, or what went wrong, or nothing yet.
fn read(inout srv: Server, p: Word, k: Word, buf: Word, n: Word) {
    let rlen = srv.tcp.tcbs[k].rlen;
    if rlen == 0 {
        if srv.tcp.tcbs[k].fin_rcvd {
            answer(inout srv, p, 0);
        } else if srv.tcp.tcbs[k].state == State::Dead {
            let e = srv.tcp.tcbs[k].err;
            answer(inout srv, p, e);
        }
        return;
    }
    // What it holds, or n.
    let n = builtin::min(n, rlen);
    // A copy for each piece of the ring. A failed read takes nothing: the
    // octets stay for the next one. The second piece's address may wrap
    // past the largest word, to a negative one the kernel refuses, as it
    // refuses the first's.
    let q = srv.tcp.tcbs[k].rx(0, n);
    if failed_out(p, buf, q[0]) || failed_out(p, buf.wrapping_add(q[0].len()), q[1]) {
        answer(inout srv, p, E_FAULT);
        return;
    }
    // The answer is the commit point: nothing else runs in this server
    // between the copy and it, and a reader killed before it arrives did
    // not read.
    srv.tcp.calls.forget(p);
    if sys::reply(p, [n, 0, 0, 0]) != 0 {
        return;
    }
    // Taken only now, so the window the ACK offers counts only what was
    // read.
    srv.tcp.tcbs[k].rx_drop(n);
    if srv.tcp.tcbs[k].state == State::Est && !srv.tcp.tcbs[k].fin_rcvd {
        tcp::ack(inout srv, k); // tell the other end there is room
    }
}

// Process `p`'s write of `n` octets from `buf` to connection `k`, `done`
// of them in: room for some of the rest.
fn write(inout srv: Server, p: Word, k: Word, buf: Word, n: Word, done: Word) {
    if srv.tcp.tcbs[k].state == State::Dead {
        // Reset or timed out: say how much went in, as the other end may
        // have had some; the next call finds the connection dead, with
        // none in.
        let r = if done != 0 { done } else { srv.tcp.tcbs[k].err };
        answer(inout srv, p, r);
        return;
    }
    let len = srv.tcp.tcbs[k].len;
    let room = TBUF - len;
    if room == 0 {
        return; // held as it was, its deadline too
    }
    // The room, or the rest: done is below n, so the rest is more than 0.
    let m = builtin::min(n - done, room);
    // A copy for each piece of the ring; the part is queued once both are
    // in. An address that wraps past the largest word is refused, as in
    // read.
    let q = srv.tcp.tcbs[k].tx(len, m);
    let src = buf.wrapping_add(done);
    if failed_in(p, src, q[0]) || failed_in(p, src.wrapping_add(q[0].len()), q[1]) {
        // What went in before is queued and goes, so say how much, or
        // E_FAULT when none did.
        answer(inout srv, p, if done != 0 { done } else { E_FAULT });
        return;
    }
    srv.tcp.tcbs[k].len += m;
    let done = done + m; // at most n
    if done == n {
        answer(inout srv, p, n); // all of it
        return;
    }
    // Some went in: the wait starts again, at the connection's limit as
    // it is now.
    let dead = deadline(srv.tcp.tcbs[k].wlimit);
    srv.tcp.calls.hold(p, Held::Write { tcb: k, buf: buf, n: n, done: done, dead: dead });
}

// Process `p`'s held accept takes connection `k`, established for it
// and not yet accepted: it gets a descriptor. tcp::step comes to the
// connections lowest first, so the lowest queued is taken first, as the
// look this replaced took it.
pub fn accept(inout srv: Server, p: Word, k: Word) {
    // A descriptor first: with none free (E_MFILE) it stays queued,
    // unreset, for an accept that can take it.
    let fd = sys::reserve(p);
    if fd < 0 {
        answer(inout srv, p, fd);
        return;
    }
    let r = sys::fill(p, fd, k);
    if r < 0 {
        answer(inout srv, p, r); // the caller has ended: queued for tcp::ended
        return;
    }
    srv.tcp.tcbs[k].parent = None;
    let raddr = srv.tcp.tcbs[k].raddr.word();
    let rport = srv.tcp.tcbs[k].rport.word();
    srv.tcp.calls.forget(p);
    sys::reply(p, [r, raddr, rport, 0]);
}
