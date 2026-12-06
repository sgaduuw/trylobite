//! tcpfill PORT N TICKS, tcpfill hold PORT LIMIT TICKS: what a listener
//! with a limit lets in, and what that leaves for others (ipd's
//! per-listener limits, user/rust/ipd/src/tcp.rs), on a looped link.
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

use core::sync::atomic::{AtomicU32, Ordering};
use trystd::net::{TcpListener, TcpStream};
use trystd::prelude::*;
use trystd::thread;

trystd::main!(run);

const USAGE: &str = "usage: tcpfill PORT N TICKS | tcpfill hold PORT LIMIT TICKS";
const ADDR: &str = "10.0.0.2";
/// The port of the listener that has room, and its limit.
const OTHER: u16 = 7090;
/// How long a thread that has its connection sleeps, over and over,
/// until the process ends.
const KEEP: u32 = 1_000_000;

/// How long, and how many times, to wait for a server to listen: at
/// most 10,000,000 ticks in all.
const STEP: u32 = 100_000;
const TRIES: u32 = 100;

/// Connects that came back with a connection.
static IN: AtomicU32 = AtomicU32::new(0);

fn options() -> Option<(bool, u16, u32, u32)> {
    let mut args = env::args().skip(1);
    let first = args.next()?;
    let hold = first == "hold";
    let port = if hold { args.next()? } else { first }.parse().ok().filter(|&p| p != 0)?;
    let n = args.next()?.parse().ok()?;
    let ticks = args.next()?.parse().ok()?;
    args.next().is_none().then_some((hold, port, n, ticks))
}

/// A connect to PORT, tried again while nothing listens there yet: the
/// server a test starts beside tcpfill may not be listening when it
/// starts. A SYN dropped for a limit is not that, and waits in connect.
fn connect(port: u16) -> io::Result<TcpStream> {
    for _ in 0..TRIES {
        match TcpStream::connect((ADDR, port)) {
            Err(e) if e.kind() == io::ErrorKind::ConnectionRefused => thread::sleep_ticks(STEP),
            r => return r,
        }
    }
    TcpStream::connect((ADDR, port))
}

fn run() -> io::Result<i32> {
    let Some((hold, port, n, ticks)) = options() else {
        eprintln!("{USAGE}");
        return Ok(2);
    };
    if hold {
        let _listener = TcpListener::bind_with_limit((ADDR, port), n)?;
        println!("held");
        io::stdout().flush()?;
        thread::sleep_ticks(ticks);
        return Ok(0);
    }
    for _ in 0..n {
        // Never joined: a connect that is refused does not come back.
        drop(thread::spawn(move || {
            let conn = connect(port);
            if conn.is_ok() {
                IN.fetch_add(1, Ordering::AcqRel);
            }
            loop {
                thread::sleep_ticks(KEEP);
            }
        }));
    }
    thread::sleep_ticks(ticks);
    println!("in {} of {n}", IN.load(Ordering::Acquire));
    let other = TcpListener::bind_with_limit((ADDR, OTHER), 1)?;
    let _client = TcpStream::connect((ADDR, OTHER))?;
    println!("other ok");
    drop(other);
    Ok(0)
}
