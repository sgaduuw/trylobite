//! ping HOST [COUNT]: send COUNT echo requests (3 if not given) to HOST,
//! an IPv4 address a.b.c.d or a name to resolve, through the IP server,
//! one after another, and say for each how long its reply took in
//! milliseconds, by the monotonic clock, or that none came in time, as
//! Unix's ping -c does. Exit with 0 if any
//! reply came, 1 if none did, the name has no address or the network
//! failed, and 2 for bad arguments or no IP server.
#![no_std]

use trynum::Word;
use trystd::io::ErrorKind;
use trystd::prelude::*;
use trystd::sys;
use trystd::time::Instant;

trystd::main!(run);

/// Ticks to wait for each reply: a second, as ipd waits before it sends
/// a TCP segment again (RTO, servers/ipd/src/tcp.rs). The first ping's
/// ARP and echo exchange alone takes some 76,000 ticks on one hart, so a
/// tenth of a second left no room for anything else that runs meanwhile.
const WAIT: Word = Word::new(1_000_000);

fn usage() -> Word {
    Line::new().str("usage: ping HOST [COUNT]").eprint();
    Word::new(2)
}

fn run() -> Word {
    let mut args = env::args().skip(1);
    let (host, count) = match (args.next(), args.next(), args.next()) {
        (Some(host), None, _) => (host, Word::new(3)),
        (Some(host), Some(n), None) => match number(n) {
            Some(c) if c > Word::ZERO => (host, c),
            _ => return usage(),
        },
        _ => return usage(),
    };
    if sys::IP.pid_w().is_err() {
        Line::new().str("ping: no IP server").eprint();
        return Word::new(2);
    }
    let to = match net::host_address(host) {
        Ok(a) => a,
        Err(e) => {
            Line::new().str("ping: ").str(host).str(": ").error(&e).eprint();
            return Word::ONE;
        }
    };
    let mut replies = Word::ZERO;
    let wrap = Word::new(65_536);
    let mut line = Line::new();
    let mut seq = Word::ZERO;
    while seq < count {
        seq += Word::ONE;
        let sent = Instant::now();
        match net::ping_w(to, seq % wrap, WAIT) {
            Ok(_) => {
                let took = sent.elapsed();
                replies += Word::ONE;
                line.str("reply from ").str(host).str(": seq ").emit(seq);
                line.str(", ").millis(took).str(" ms");
            }
            Err(e) if e.kind() == ErrorKind::TimedOut => {
                line.str("no reply from ").str(host).str(": seq ").emit(seq);
            }
            Err(e) => {
                let why = match e.raw_os_error() {
                    Some(sys::E_NOROUTE) => "no route there",
                    Some(sys::E_IO) => "the network is down",
                    Some(sys::E_BUSY) => "another ping is under way",
                    _ => "failed",
                };
                Line::new().str("ping: ").str(host).str(": ").str(why).eprint();
                return Word::ONE;
            }
        }
        if line.print().is_err() {
            return Word::ONE;
        }
    }
    if replies > Word::ZERO { Word::ZERO } else { Word::ONE }
}

/// A number of up to six decimal digits.
fn number(s: &str) -> Option<Word> {
    if s.is_empty() || s.len() > 6 || !s.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    Some(s.bytes().fold(Word::ZERO, |n, b| n * Word::new(10) + Word::from(b - b'0')))
}
