//! ntpsd OFFSET: an NTP server for the tests, on UDP port 123, whose
//! time is the machine's own clock moved by OFFSET seconds, later or,
//! with a "-", earlier, so that
//! sbin/ntpd finds the clock OFFSET seconds off. `ntpsd 60 | ntpd -n
//! 10.0.0.2` runs the two side by side, as tests/dnsd.tc is run; it
//! ends once no question has come for IDLE ticks. OFFSET "kiss" answers with a kiss
//! of death instead, as a server that will not serve does.
#![no_std]

use trystd::net::{Ipv4Addr, UdpSocket};
use trystd::prelude::*;
use trystd::time::SystemTime;
use trynum::Word;

trystd::main!(run);

const IDLE: Word = Word::new(3_000_000);
/// Seconds from 1900-01-01, where NTP counts from, to 1970-01-01.
const NTP_UNIX: Word = Word::new(2_208_988_800);
/// NTP's seconds and fractions are 32 bits.
const TWO_32: Word = Word::new(1 << 32);

fn run() -> io::Result<Word> {
    let mut args = env::args().skip(1);
    let offset = args.next().unwrap_or("0");
    let kiss = offset == "kiss";
    let offset = if kiss { Word::ZERO } else { seconds(offset) };
    let mut socket = UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 123))?;
    socket.set_read_timeout_ticks_w(Some(IDLE))?;
    let mut got = [0u8; 48];
    loop {
        let (n, from) = match socket.recv_from(&mut got) {
            Ok(x) => x,
            Err(e) if e.kind() == io::ErrorKind::TimedOut => return Ok(Word::ZERO),
            Err(e) => return Err(e),
        };
        if n < 48 || got[0] & 7 != 3 {
            continue;
        }
        // A time before 1900 has no NTP time to give: no reply.
        let now = SystemTime::now();
        let secs = now.unix_seconds_w() + offset + NTP_UNIX;
        if secs < Word::ZERO {
            continue;
        }
        // The fraction is µs × 2^32 / 10^6, which is µs × 4294.967296:
        // in two parts, so that no product outgrows a word.
        let us = now.subsec_nanos_w() / Word::new(1000);
        let frac = us * Word::new(4294) + us * Word::new(967_296) / Word::new(1_000_000);
        let mut stamp = [0u8; 8];
        stamp[..4].copy_from_slice(&be32(secs % TWO_32));
        stamp[4..].copy_from_slice(&be32(frac));
        let mut out = [0u8; 48];
        out[0] = (got[0] & 0x38) | 4; // their version, mode 4 (server)
        out[1] = if kiss { 0 } else { 2 }; // stratum
        // The reference: for stratum 2, its own server's address.
        out[12..16].copy_from_slice(if kiss { b"DENY" } else { &[192, 0, 2, 1] });
        out[16..24].copy_from_slice(&stamp); // reference
        out[24..32].copy_from_slice(&got[40..48]); // originate: their transmit
        out[32..40].copy_from_slice(&stamp); // receive
        out[40..48].copy_from_slice(&stamp); // transmit
        socket.send_to(&out, from)?;
    }
}

/// Whole seconds, perhaps negative.
fn seconds(text: &str) -> Word {
    let (negative, digits) = match text.strip_prefix('-') {
        Some(rest) => (true, rest),
        None => (false, text),
    };
    let n = digits.bytes().fold(Word::ZERO, |n, b| n * Word::new(10) + Word::from(b - b'0'));
    if negative { -n } else { n }
}

/// `n`, 0 to 2^32 - 1, as four bytes, the highest first.
fn be32(n: Word) -> [u8; 4] {
    let (mut out, mut n) = ([0u8; 4], n);
    for b in out.iter_mut().rev() {
        *b = (n % Word::new(256)).to_u8().unwrap_or(0);
        n = n / Word::new(256);
    }
    out
}
