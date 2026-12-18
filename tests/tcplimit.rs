//! tcplimit CASE: ipd's per-listener limits and reservations
//! (servers/ipd/src/tcp.rs, `count`, `reserved`, admission), one case
//! a run, on a looped link; prints `ok CASE`, or says what went wrong
//! and exits 1.
//!
//! A loopback connection is two of ipd's entries: the connecting end,
//! which is outgoing and counts against no listener, and the accepted
//! end, which counts against its port's listener. ipd keeps
//! `NTCP - UNRESERVED` (28) of its `NTCP` (32) entries for listeners at
//! most; the cases' limits and counts are worked out for those.
//!
//! - limit: a listener of limit 2 holds one accepted connection and one
//!   not yet accepted; a third connect waits until a pair closes.
//! - default: `bind` gives 4; a fifth connect waits.
//! - reserve: A (20) in a thread and B (8): four connections to B leave
//!   24 reserved and 24 free, so a fifth connect anywhere is
//!   `StorageFull`; once a pair has gone, one to A is taken.
//! - overcommit: beside A's 20, a listen with 9 is refused, and the
//!   caller's earlier listener still takes connections.
//! - release: a listener of 24 stopped, or its thread ended without
//!   stopping it, gives its reservation back at once.
//! - closing: an accepted end still open counts after the other end has
//!   closed.
//! - outgoing: an outgoing connection from port P does not count against
//!   a listener that later takes P.
//! - echo: a SYN to the echo service is taken only when more entries are
//!   free than listeners hold back.
//! - orphan: a thread that listens again elsewhere leaves its accepted
//!   connections counted to nobody; a listener may then take only what
//!   the others do not hold back, not entries another listener needs.
#![no_std]

use core::sync::atomic::{AtomicU32, Ordering};
use trynum::Word;
use trystd::net::{Ipv4Addr, SocketAddrV4, TcpListener, TcpStream};
use trystd::prelude::*;
use trystd::sys;

trystd::main!(run);

const ADDR: Ipv4Addr = Ipv4Addr::new(10, 0, 0, 2);
const A: Word = Word::new(7081);
const B: Word = Word::new(7082);
const C: Word = Word::new(7083);
const D: Word = Word::new(7084);
const ECHO: Word = Word::new(7);
const _: () = assert!(
    sys::NTCP == 32 && sys::UNRESERVED == 4 && sys::LISTEN_DEFAULT == 4,
    "the cases' limits and counts are worked out for these (include/layout.s)"
);

/// Ticks a connect past a limit is given to come back, as it would if its
/// SYN were taken: well over what a loopback handshake takes (a window
/// of segments is about a million ticks on this link, tests/tcptimeout.rs),
/// and well under the some 15,000,000 a connect sends its SYN again for
/// before it gives up (tcp.rs, RTO and TRIES), so it is still trying when
/// room is made.
const WAIT: Word = Word::new(4_000_000);
/// How long, and how many times, to wait for another thread or for ipd to
/// free an entry: at most 5,000,000 ticks in all.
const STEP: Word = Word::new(100_000);
const TRIES: usize = 50;
/// How many times a thread that holds a listener waits for main's go: at
/// most 30,000,000 ticks, past a WAIT and all of a connect's SYNs.
const PARK: usize = 300;

/// A thread has listened; main says go; a thread has stopped; main has
/// seen it stop; a connect aside has come back.
static READY: AtomicU32 = AtomicU32::new(0);
static GO: AtomicU32 = AtomicU32::new(0);
static STOPPED: AtomicU32 = AtomicU32::new(0);
static BACK: AtomicU32 = AtomicU32::new(0);
static DONE: AtomicU32 = AtomicU32::new(0);
/// orphan: a thread has accepted its connections; it listens elsewhere.
static ACCEPTED: AtomicU32 = AtomicU32::new(0);
static MOVED: AtomicU32 = AtomicU32::new(0);

/// A check that did not come out as it should: the program fails.
fn wrong(what: &str) -> io::Error {
    esayln!("tcplimit: ", what);
    io::Error::from_raw_w(sys::word::E_INVAL)
}

/// ADDR at `port`.
fn at(port: Word) -> io::Result<SocketAddrV4> {
    SocketAddrV4::new_w(ADDR, port).ok_or_else(|| wrong("no such port"))
}

fn full<T>(r: &io::Result<T>) -> bool {
    matches!(r, Err(e) if e.kind() == io::ErrorKind::StorageFull)
}

fn set(flag: &AtomicU32) {
    flag.store(1, Ordering::Release);
}

/// Wait for `flag`, a STEP at a time, at most `tries` times.
fn wait_for(flag: &AtomicU32, tries: usize, what: &str) -> io::Result<()> {
    for _ in 0..tries {
        if flag.load(Ordering::Acquire) != 0 {
            return Ok(());
        }
        thread::sleep_ticks_w(STEP);
    }
    Err(wrong(what))
}

/// A thread that listens on `port` with `limit`, says READY, and stops
/// once main says GO.
fn hold(port: Word, limit: Word) -> thread::JoinHandle<io::Result<()>> {
    thread::spawn(move || {
        let l = TcpListener::bind_with_limit_w(at(port)?, limit)?;
        set(&READY);
        wait_for(&GO, PARK, "no go")?;
        drop(l);
        Ok(())
    })
}

/// A connect to `port` in a thread of its own, which sets DONE when it
/// comes back.
fn connect_aside(port: Word) -> thread::JoinHandle<io::Result<TcpStream>> {
    thread::spawn(move || {
        let r = at(port).and_then(TcpStream::connect);
        set(&DONE);
        r
    })
}

/// The connect aside has not come back after WAIT: its SYN was dropped.
fn still_waiting(what: &str) -> io::Result<()> {
    thread::sleep_ticks_w(WAIT);
    if DONE.load(Ordering::Acquire) != 0 {
        return Err(wrong(what));
    }
    Ok(())
}

/// A connection to `listener`, on `port`, and its accepted end.
fn pair(listener: &TcpListener, port: Word) -> io::Result<(TcpStream, TcpStream)> {
    let client = TcpStream::connect(at(port)?)?;
    let (server, _) = listener.accept()?;
    Ok((client, server))
}

fn limit() -> io::Result<()> {
    let listener = TcpListener::bind_with_limit_w(at(A)?, Word::new(2))?;
    let (c, s) = pair(&listener, A)?;
    let _waiting = TcpStream::connect(at(A)?)?; // not accepted: it counts too
    let third = connect_aside(A);
    still_waiting("a third connection got past a limit of 2")?;
    drop(c);
    drop(s);
    third.join()??;
    Ok(())
}

fn default() -> io::Result<()> {
    let _listener = TcpListener::bind(at(A)?)?;
    let mut held = Vec::new();
    for _ in 0..sys::index::LISTEN_DEFAULT {
        held.push(TcpStream::connect(at(A)?)?);
    }
    let _fifth = connect_aside(A);
    still_waiting("a fifth connection got past the default of 4")
}

fn reserve() -> io::Result<()> {
    let a = thread::spawn(|| -> io::Result<()> {
        let a = TcpListener::bind_with_limit_w(at(A)?, Word::new(20))?;
        set(&READY);
        let _ = a.accept()?;
        Ok(())
    });
    wait_for(&READY, TRIES, "A was not listened on")?;
    let b = TcpListener::bind_with_limit_w(at(B)?, Word::new(8))?;
    let mut pairs = Vec::new();
    for _ in 0..4 {
        pairs.push(pair(&b, B)?);
    }
    // B counts 4 and holds 4 back, A holds 20 back: 24 reserved, and 24
    // of the 32 free.
    if !full(&TcpStream::connect(at(A)?)) {
        return Err(wrong("a connect to A took a reserved entry"));
    }
    if !full(&TcpStream::connect(at(B)?)) {
        return Err(wrong("a connect to B took a reserved entry"));
    }
    drop(pairs.pop());
    // Once enough of its entries are free: its outgoing end alone gives
    // 25 free against 24 reserved (B still counts 4), both give 26
    // against 25. The new pair may come while the old accepted end
    // lingers: 9 entries at most.
    let mut tries = 0;
    let _to_a = loop {
        match TcpStream::connect(at(A)?) {
            Ok(c) => break c,
            Err(e) if e.kind() == io::ErrorKind::StorageFull && tries < TRIES => {
                tries += 1;
                thread::sleep_ticks_w(STEP);
            }
            Err(e) => return Err(e),
        }
    };
    a.join()?
}

fn overcommit() -> io::Result<()> {
    let a = hold(A, Word::new(20));
    wait_for(&READY, TRIES, "A was not listened on")?;
    let b = TcpListener::bind_with_limit_w(at(B)?, Word::new(4))?;
    if !full(&TcpListener::bind_with_limit_w(at(C)?, Word::new(9))) {
        return Err(wrong("a limit of 9 beside 20 was not refused"));
    }
    let _p = pair(&b, B)?; // the refused listen left B as it was
    set(&GO);
    a.join()?
}

fn release() -> io::Result<()> {
    // Stopping gives it back at once, while the thread still runs.
    let t = thread::spawn(|| -> io::Result<()> {
        let l = TcpListener::bind_with_limit_w(at(A)?, Word::new(24))?;
        set(&READY);
        wait_for(&GO, PARK, "no go")?;
        drop(l);
        set(&STOPPED);
        wait_for(&BACK, PARK, "no word back")
    });
    wait_for(&READY, TRIES, "A was not listened on")?;
    if !full(&TcpListener::bind_with_limit_w(at(B)?, Word::new(9))) {
        return Err(wrong("9 fit beside 24"));
    }
    set(&GO);
    wait_for(&STOPPED, TRIES, "A was not stopped")?;
    drop(TcpListener::bind_with_limit_w(at(B)?, Word::new(9))?);
    set(&BACK);
    t.join()??;

    // A thread that ends listening gives it back too (NOTE_ENDED, by
    // the thread's number): forgotten, the listener sends no stop.
    READY.store(0, Ordering::Release);
    GO.store(0, Ordering::Release);
    let t = thread::spawn(|| -> io::Result<()> {
        let l = TcpListener::bind_with_limit_w(at(A)?, Word::new(24))?;
        set(&READY);
        wait_for(&GO, PARK, "no go")?;
        core::mem::forget(l);
        Ok(())
    });
    wait_for(&READY, TRIES, "A was not listened on again")?;
    if !full(&TcpListener::bind_with_limit_w(at(B)?, Word::new(9))) {
        return Err(wrong("9 fit beside 24 again"));
    }
    set(&GO);
    // Ended once join returns, and ipd hears of an end before any call
    // after it (receive takes notices first).
    t.join()??;
    drop(TcpListener::bind_with_limit_w(at(B)?, Word::new(9))?);
    Ok(())
}

fn closing() -> io::Result<()> {
    let listener = TcpListener::bind_with_limit_w(at(A)?, Word::new(1))?;
    let (c, s) = pair(&listener, A)?;
    drop(c); // its FIN goes; the accepted end is still open
    let next = connect_aside(A);
    still_waiting("a connection got in while the accepted end was open")?;
    drop(s);
    next.join()??;
    Ok(())
}

fn outgoing() -> io::Result<()> {
    let listener = TcpListener::bind(at(A)?)?;
    let _out = TcpStream::connect(at(A)?)?;
    let (_s, from) = listener.accept()?;
    let p = from.port_w(); // the outgoing connection's own port
    let t = thread::spawn(move || -> io::Result<()> {
        let l = TcpListener::bind_with_limit_w(at(p)?, Word::new(1))?;
        set(&READY);
        let _ = l.accept()?;
        Ok(())
    });
    wait_for(&READY, TRIES, "P was not listened on")?;
    let _in = TcpStream::connect(at(p)?)?;
    t.join()?
}

fn echo() -> io::Result<()> {
    let a = hold(A, Word::new(20));
    wait_for(&READY, TRIES, "A was not listened on")?;
    let b = TcpListener::bind_with_limit_w(at(B)?, Word::new(8))?;
    let mut pairs = Vec::new();
    for _ in 0..3 {
        pairs.push(pair(&b, B)?);
    }
    // 26 free, 25 reserved: the connect is taken, and leaves 25 free, so
    // the echo service's end of it is not.
    let e = connect_aside(ECHO);
    still_waiting("the echo service took a reserved entry")?;
    drop(pairs.pop()); // 27 free, 26 reserved, once both ends have gone
    e.join()??;
    set(&GO);
    a.join()?
}

fn orphan() -> io::Result<()> {
    let t = thread::spawn(|| -> io::Result<()> {
        let a = TcpListener::bind_with_limit_w(at(A)?, Word::new(6))?;
        set(&READY);
        let mut accepted = Vec::new();
        for _ in 0..6 {
            accepted.push(a.accept()?);
        }
        set(&ACCEPTED);
        wait_for(&GO, PARK, "no go")?;
        // In place of A, so A's six accepted ends count to no listener.
        let d = TcpListener::bind_with_limit_w(at(D)?, Word::new(20))?;
        core::mem::forget(a); // dropped, it would stop D
        set(&MOVED);
        wait_for(&BACK, PARK, "no word back")?;
        drop(accepted);
        drop(d);
        Ok(())
    });
    wait_for(&READY, TRIES, "A was not listened on")?;
    let b = TcpListener::bind_with_limit_w(at(B)?, Word::new(1))?;
    let mut clients = Vec::new();
    for _ in 0..6 {
        clients.push(TcpStream::connect(at(A)?)?);
    }
    wait_for(&ACCEPTED, TRIES, "A's connections were not accepted")?;
    let _b = TcpStream::connect(at(B)?)?; // B's one, not accepted
    let aside = connect_aside(B);
    still_waiting("a second connection got past B's limit of 1")?;
    set(&GO);
    wait_for(&MOVED, TRIES, "D was not listened on")?;
    let more = TcpListener::bind_with_limit_w(at(B)?, Word::new(4))?;
    core::mem::forget(b); // dropped, it would stop B
    // 15 entries in use (six pairs, B's pair, the connect aside's end),
    // 17 free; D holds 20 back and B 3, so B may take none: every free
    // entry is D's.
    still_waiting("B took an entry held back for D")?;
    set(&BACK);
    drop(clients);
    t.join()??;
    // With the six pairs gone, 29 free: B takes the connect aside.
    aside.join()??;
    drop(more);
    Ok(())
}

fn run() -> io::Result<()> {
    let case = env::args().nth(1).unwrap_or("");
    match case {
        "limit" => limit()?,
        "default" => default()?,
        "reserve" => reserve()?,
        "overcommit" => overcommit()?,
        "release" => release()?,
        "closing" => closing()?,
        "outgoing" => outgoing()?,
        "echo" => echo()?,
        "orphan" => orphan()?,
        _ => return Err(wrong("usage: tcplimit CASE")),
    }
    sayln!("ok ", case);
    Ok(())
}
