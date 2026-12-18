//! tcpfill PORT N TICKS, tcpfill hold PORT LIMIT TICKS: what a listener
//! with a limit lets in, and what that leaves for others (ipd's
//! per-listener limits, servers/ipd/src/tcp.rs), on a looped link.
//!
//! Fill opens N connections to PORT, each from a thread of its own, and
//! sends nothing on them. After TICKS ticks it prints `in K of N`, K the
//! connects that came back with a connection (a connect past the
//! listener's limit has its SYN dropped, and goes on trying), then
//! listens on a port nobody else uses with a limit of 1, connects to it
//! and prints `other ok`: a listener that is full does not stop another
//! one. It exits 0 at once, without waiting for the connects still
//! trying; ending the process ends their threads. The threads that got
//! in keep their connections open until then, so that the room they
//! take is not given back.
//!
//! Hold listens on PORT with LIMIT, prints `held`, and sleeps TICKS
//! ticks, for a test that needs ipd's reservations used up.
#![no_std]

use core::sync::atomic::{AtomicUsize, Ordering};
use trynum::Word;
use trystd::net::{Ipv4Addr, SocketAddrV4, TcpListener, TcpStream};
use trystd::prelude::*;
use trystd::thread;

trystd::main!(run);

const USAGE: &str = "usage: tcpfill PORT N TICKS | tcpfill hold PORT LIMIT TICKS";
const ADDR: Ipv4Addr = Ipv4Addr::new(10, 0, 0, 2);
/// The listener that has room, and its limit.
const OTHER: &str = "10.0.0.2:7090";
/// How long a thread that has its connection sleeps, over and over,
/// until the process ends.
const KEEP: Word = Word::new(1_000_000);

/// How long, and how many times, to wait for a server to listen: at
/// most 10,000,000 ticks in all.
const STEP: Word = Word::new(100_000);
const TRIES: usize = 100;

/// Connects that came back with a connection.
static IN: AtomicUsize = AtomicUsize::new(0);

/// A decimal number, as many digits as a word holds.
fn number(s: &str) -> Option<Word> {
    if s.is_empty() {
        return None;
    }
    s.bytes().try_fold(Word::ZERO, |n, b| {
        let d = b.checked_sub(b'0').filter(|d| *d < 10)?;
        n.checked_mul(Word::new(10))?.checked_add(Word::from(d))
    })
}

fn options() -> Option<(bool, SocketAddrV4, Word, Word)> {
    let mut args = env::args().skip(1);
    let first = args.next()?;
    let hold = first == "hold";
    let port = number(if hold { args.next()? } else { first }).filter(|&p| p != Word::ZERO)?;
    let at = SocketAddrV4::new_w(ADDR, port)?;
    let n = number(args.next()?)?;
    let ticks = number(args.next()?)?;
    args.next().is_none().then_some((hold, at, n, ticks))
}

/// A connect to `at`, tried again while nothing listens there yet: the
/// server a test starts beside tcpfill may not be listening when it
/// starts. A SYN dropped for a limit is not that, and waits in connect.
fn connect(at: SocketAddrV4) -> io::Result<TcpStream> {
    for _ in 0..TRIES {
        match TcpStream::connect(at) {
            Err(e) if e.kind() == io::ErrorKind::ConnectionRefused => thread::sleep_ticks_w(STEP),
            r => return r,
        }
    }
    TcpStream::connect(at)
}

fn run() -> io::Result<Word> {
    let Some((hold, at, n, ticks)) = options() else {
        esayln!(USAGE);
        return Ok(Word::new(2));
    };
    if hold {
        let _listener = TcpListener::bind_with_limit_w(at, n)?;
        sayln!("held");
        thread::sleep_ticks_w(ticks);
        return Ok(Word::ZERO);
    }
    let mut k = Word::ZERO;
    while k < n {
        // Never joined: a connect that is refused does not come back.
        drop(thread::spawn(move || {
            let conn = connect(at);
            if conn.is_ok() {
                IN.fetch_add(1, Ordering::AcqRel);
            }
            loop {
                thread::sleep_ticks_w(KEEP);
            }
        }));
        k += Word::ONE;
    }
    thread::sleep_ticks_w(ticks);
    sayln!("in ", IN.load(Ordering::Acquire), " of ", n);
    let other = TcpListener::bind_with_limit_w(OTHER, Word::ONE)?;
    let _client = TcpStream::connect(OTHER)?;
    sayln!("other ok");
    drop(other);
    Ok(Word::ZERO)
}
