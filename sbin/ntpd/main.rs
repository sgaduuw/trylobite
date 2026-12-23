//! ntpd [-n | -q] [SERVER]: keep the time of day right by asking NTP
//! servers (SNTP, RFC 4330): the addresses of pool.ntp.org, or of the
//! SERVER named, up to SOURCES of them, or the one address given.
//! /etc/init starts it: each round it asks every source, steps the clock
//! by the offset the one with the shortest round trip found, then waits
//! POLL ticks (about 17 minutes on a live machine), RETRY after a round
//! with no answer, which also looks the name up again. It keeps a log,
//! /var/log/ntpd (sbin/logd), of when it first sets the clock and when it
//! has to step it by more than STEP_LOUD. A failure it reports once it has
//! failed QUIET rounds in a row, and not again until an answer comes: with
//! no logd the console has these lines, and a machine run without a
//! network should not have it in the middle of a session.
//!
//! While it waits it serves as "ntp" (NTP_PROTOCOL): NTP_STATUS gives
//! its state as text, which sbin/ntpctl shows (docs/kernel.md, The time
//! of day, for the format).
//!
//! -q asks once, sets the clock and exits, as ntpd -q does. -n asks
//! once and prints what each source said, setting nothing; any program
//! may do that, while setting the clock is for programs init starts (the
//! kernel says "not allowed" to the rest). In Rust, over trystd's net,
//! time and sys.
#![no_std]

use trystd::io::form::Pad0;
use trystd::io::Piece;
use trystd::net::{Ipv4Addr, ToSocketAddrs, UdpSocket};
use trystd::prelude::*;
use trystd::sys::{self, Received, word};
use trystd::time::{self as clock, Duration, Instant, SystemTime};
use trynum::{DWord, Word};

trystd::main!(run);

const USAGE: &str = "usage: ntpd [-n | -q] [SERVER]";
const SERVER: &str = "pool.ntp.org";
const SOURCES: usize = 4; // addresses of a name to ask at most

const POLL: Word = Word::new(1_024_000_000); // ticks between rounds: 1,024 s at a million a second,
const RETRY: Word = Word::new(64_000_000); // and after a round with no answer, 64 s
const WAIT: Word = Word::new(1_000_000); // ticks to wait for each answer,
const TRIES: usize = 3; // and how many times to ask
const QUIET: Word = Word::new(3); // failed rounds in a row before one is reported
/// µs: a step this large is worth a line in the log.
const STEP_LOUD: DWord = DWord::from_words(Word::ZERO, Word::new(128_000));

/// Seconds from 1900-01-01, where NTP counts from, to 1970-01-01.
const NTP_UNIX: Word = Word::new(2_208_988_800);
const MICROS: Word = Word::new(1_000_000);
/// NTP's seconds and fractions are 32 bits.
const TWO_32: Word = Word::new(1 << 32);

#[derive(PartialEq)]
enum Mode {
    Daemon,
    Once,
    Show,
}

fn run() -> Word {
    let mut mode = Mode::Daemon;
    let mut server = SERVER;
    let mut named = false;
    for arg in env::args().skip(1) {
        match arg {
            "-q" if mode == Mode::Daemon => mode = Mode::Once,
            "-n" if mode == Mode::Daemon => mode = Mode::Show,
            _ if !named && !arg.starts_with('-') => {
                server = arg;
                named = true;
            }
            _ => {
                esayln!(USAGE);
                return Word::new(2);
            }
        }
    }
    if mode == Mode::Daemon {
        return daemon(server);
    }
    let mut ntp = Ntp::new(server);
    if let Err(e) = ntp.resolve() {
        esayln!("ntpd: ", server, ": ", &e);
        return Word::ONE;
    }
    let best = ntp.round();
    for s in &ntp.sources {
        match s.last {
            Ok(()) if mode == Mode::Show => {
                let x = s.sample();
                let (name, stratum) = (ntp.name(s.ip), Word::from(x.stratum));
                sayln!(name, ": offset ", Secs(x.offset), " s, delay ", Secs(x.delay), " s, stratum ", stratum);
            }
            Ok(()) => {}
            Err(e) => esayln!("ntpd: ", ntp.name(s.ip), ": ", e),
        }
    }
    match best {
        None => Word::ONE,
        Some(_) if mode == Mode::Show => Word::ZERO,
        Some(i) => match ntp.step(i) {
            Ok(()) => {
                let _ = ntp.stepped_by(i).print();
                Word::ZERO
            }
            Err(e) => cannot_set(&e),
        },
    }
}

/// Say `line` in the daemon's log, or on the console if it has none. The
/// log is opened for each, there being few: no wait for logd at boot, and
/// one started again is found. Closing it ends the line.
fn tell(line: &mut Line) {
    if trystd::log::open("ntpd").and_then(|mut log| log.write_all(line.as_bytes())).is_err() {
        line.eprint();
    }
}

/// The clock may not be set: say so, to whoever started this, and exit
/// with 1.
fn cannot_set(e: &io::Error) -> Word {
    esayln!("ntpd: setting the clock: ", e);
    Word::ONE
}

/// Ask, step, serve status until the next round, for ever: an exit only
/// when the clock may not be set, which asking again will not change.
fn daemon(server: &str) -> Word {
    let mut ntp = Ntp::new(server);
    // Without the name (another ntpd has it) it still keeps time.
    let serving = sys::register(b"ntp\0", word::NTP_PROTOCOL).is_ok();
    let mut failures = Word::ZERO;
    loop {
        let answered = match ntp.resolve() {
            Ok(()) => ntp.round(),
            Err(e) => {
                ntp.failure = e.description();
                None
            }
        };
        let wait = match answered {
            Some(i) => {
                let loud = !ntp.synced || abs(ntp.sources[i].sample().offset) >= STEP_LOUD;
                if let Err(e) = ntp.step(i) {
                    return cannot_set(&e);
                }
                if loud {
                    tell(&mut ntp.stepped_by(i));
                }
                failures = Word::ZERO;
                POLL
            }
            None => {
                failures = failures + Word::ONE;
                if failures == QUIET {
                    tell(say!(Line::new(); "ntpd: ", server, ": ", ntp.failure));
                }
                RETRY
            }
        };
        ntp.poll = wait;
        let until = sys::ticks() + DWord::from(wait);
        if !serving {
            sys::sleep_until(until);
            continue;
        }
        sys::alarm_until(until);
        loop {
            match sys::receive() {
                Received::Notice { note, .. } if note == word::NOTE_ALARM => break,
                Received::Notice { .. } => {}
                Received::Call { from, words, .. } => {
                    let r = match words {
                        [op, at, size, _] if op == word::NTP_STATUS => {
                            let text = ntp.status();
                            // A size below 0 is none.
                            let n = text.len().min(size.to_usize().unwrap_or(0));
                            match sys::copy_out(from, &text[..n], at) {
                                Ok(()) => sys::len(n),
                                Err(e) => e.raw_os_error().map_or(word::E_FAULT, |c| Word::new(c.into())),
                            }
                        }
                        _ => word::E_INVAL,
                    };
                    let _ = sys::reply(from, r);
                }
            }
        }
    }
}

/// What one exchange with a server found.
#[derive(Clone, Copy)]
struct Sample {
    offset: DWord, // µs to add to the clock
    delay: DWord,  // µs there and back, less the server's time
    stratum: u8,
    refid: [u8; 4],
}

/// One address of the server, and how it has answered.
struct Source {
    ip: Ipv4Addr,
    reach: Word,                    // the last 8 rounds as 8 bits, the newest lowest: 1 for an answer
    when: Option<Instant>,          // its last answer, by the monotonic clock
    last: Result<(), &'static str>, // how its last round went
    good: Option<Sample>,           // its last answer
    selected: bool,                 // its offset set the clock last
}

impl Source {
    fn sample(&self) -> &Sample {
        self.good.as_ref().expect("a source that answered")
    }
}

/// The daemon's state, which NTP_STATUS reports.
struct Ntp<'a> {
    server: &'a str,
    sources: Vec<Source>,
    synced: bool,
    stepped: Option<(Instant, DWord)>, // when the clock was last stepped, and by how much (µs)
    poll: Word,
    failure: &'static str, // why the last round failed
}

impl<'a> Ntp<'a> {
    fn new(server: &'a str) -> Ntp<'a> {
        Ntp {
            server,
            sources: Vec::new(),
            synced: false,
            stepped: None,
            poll: Word::ZERO,
            failure: "",
        }
    }

    /// Look the server up while no source has answered for 8 rounds:
    /// pools hand out other addresses, and the network may have come up.
    fn resolve(&mut self) -> io::Result<()> {
        if !self.sources.is_empty() && self.sources.iter().any(|s| s.reach != Word::ZERO) {
            return Ok(());
        }
        let ips = match self.server.parse::<Ipv4Addr>() {
            Ok(ip) => vec![ip],
            Err(_) => net::lookup_host(self.server)?,
        };
        self.sources = ips
            .into_iter()
            .take(SOURCES)
            .map(|ip| Source {
                ip,
                reach: Word::ZERO,
                when: None,
                last: Err("not asked yet"),
                good: None,
                selected: false,
            })
            .collect();
        Ok(())
    }

    /// Ask every source once: the one to take the time from (the shortest
    /// round trip), None if none answered.
    fn round(&mut self) -> Option<usize> {
        let mut best: Option<usize> = None;
        for i in 0..self.sources.len() {
            let ip = self.sources[i].ip;
            let got = exchange(ip);
            let better = match (&got, best) {
                (Ok(x), Some(b)) => x.delay < self.sources[b].sample().delay,
                (Ok(_), None) => true,
                _ => false,
            };
            let s = &mut self.sources[i];
            s.reach = (s.reach * Word::new(2)) % Word::new(256);
            s.selected = false;
            match got {
                Ok(sample) => {
                    s.reach = s.reach + Word::ONE;
                    s.when = Some(Instant::now());
                    s.good = Some(sample);
                    s.last = Ok(());
                }
                Err(e) => {
                    self.failure = e;
                    s.last = Err(e);
                }
            }
            if better {
                best = Some(i);
            }
        }
        best
    }

    /// What there is to say of the step by what source `i` found.
    fn stepped_by(&self, i: usize) -> Line {
        let s = &self.sources[i];
        let mut line = Line::new();
        say!(line; "ntpd: clock stepped by ", Secs(s.sample().offset), " s (", self.name(s.ip), ")");
        line
    }

    /// Step the clock by what source `i` found.
    fn step(&mut self, i: usize) -> io::Result<()> {
        let offset = self.sources[i].sample().offset;
        clock::step_clock(offset)?;
        self.sources[i].selected = true;
        self.synced = true;
        self.stepped = Some((Instant::now(), offset));
        Ok(())
    }

    /// An address as the server's: with its name, when that was not it.
    fn name(&self, ip: Ipv4Addr) -> Name<'a> {
        Name { server: self.server, ip }
    }

    /// NTP_STATUS: a line of words for the daemon, then one per source.
    ///   server NAME POLL-TICKS SYNCED(0/1) STEPPED-AT STEP-µs
    ///   source ADDRESS STRATUM REACH WHEN OFFSET-µs DELAY-µs SELECTED REFID
    /// STEPPED-AT and WHEN are Unix seconds, 0 for never; REACH is the
    /// last 8 rounds as a number, 1 bits for answers; REFID is the
    /// server's reference, "-" when it has said none.
    fn status(&self) -> Vec<u8> {
        // Moments are kept on the monotonic clock, which the steps do
        // not move, and told as the time of day now less how long ago.
        let today = SystemTime::now().unix_seconds();
        let unix = |t: Option<Instant>| t.map_or(Word::ZERO, |t| today - t.elapsed().as_secs());
        let (at, by) = match self.stepped {
            Some((t, by)) => (unix(Some(t)), by),
            None => (Word::ZERO, DWord::ZERO),
        };
        // Each line is short, but the name may be long: a line at a time.
        let mut out = Vec::new();
        let mut line = Line::new();
        say!(line; "server ", self.server, " ", self.poll, " ", flag(self.synced), " ", at, " ", by, "\n");
        out.extend_from_slice(line.as_bytes());
        for s in &self.sources {
            let mut line = Line::new();
            line.str("source ").ip(s.ip);
            match &s.good {
                Some(x) => say!(line; " ", Word::from(x.stratum)),
                None => say!(line; " 0"),
            };
            say!(line; " ", s.reach, " ", unix(s.when), " ");
            match &s.good {
                Some(x) => say!(line; x.offset, " ", x.delay, " ", flag(s.selected), " ", RefId(x)),
                None => say!(line; "0 0 ", flag(s.selected), " -"),
            };
            line.str("\n");
            out.extend_from_slice(line.as_bytes());
        }
        out
    }
}

fn flag(b: bool) -> Word {
    if b { Word::ONE } else { Word::ZERO }
}

fn abs(d: DWord) -> DWord {
    if d < DWord::ZERO { -d } else { d }
}

/// An address as the server's: the address alone when the server was
/// named by it, else the name and then the address.
struct Name<'a> {
    server: &'a str,
    ip: Ipv4Addr,
}

impl Piece for Name<'_> {
    fn emit_to(&self, line: &mut Line) {
        if self.server.parse::<Ipv4Addr>() != Ok(self.ip) {
            line.str(self.server).str(" ");
        }
        line.ip(self.ip);
    }
}

/// µs as seconds with a sign and six decimals: +0.004213.
struct Secs(DWord);

impl Piece for Secs {
    fn emit_to(&self, line: &mut Line) {
        line.str(if self.0 < DWord::ZERO { "-" } else { "+" });
        let (us, million) = (abs(self.0), DWord::from(MICROS));
        line.emit(us / million).str(".").emit(Pad0((us % million).words().1, 6));
    }
}

/// A server's reference: four letters for stratum 1 (a clock, such as
/// GPS), the address of its own server above.
struct RefId<'a>(&'a Sample);

impl Piece for RefId<'_> {
    fn emit_to(&self, line: &mut Line) {
        let r = self.0.refid;
        if self.0.stratum != 1 {
            line.ip(Ipv4Addr::new(r[0], r[1], r[2], r[3]));
        } else if r[0] == 0 {
            line.str("-");
        } else {
            for &c in r.iter().take_while(|&&c| c != 0) {
                line.byte(if c.is_ascii_graphic() { c } else { b'?' });
            }
        }
    }
}

/// Ask `ip` the time, TRIES times at most.
fn exchange(ip: Ipv4Addr) -> Result<Sample, &'static str> {
    let server = (ip, 123).to_socket_addr().map_err(|e| e.description())?; // NTP's port
    let mut socket = UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0)).map_err(|e| e.description())?;
    socket.set_read_timeout_ticks(Some(WAIT)).map_err(|e| e.description())?;
    let mut got = [0u8; 68]; // 48, or 68 with a key and digest
    for _ in 0..TRIES {
        // The transmit time goes out as it is and must come back as the
        // originate time, so an old or forged answer is not taken.
        let t1 = now();
        let sent = Instant::now();
        let query = request(t1);
        socket.send_to(&query, server).map_err(|e| e.description())?;
        loop {
            match socket.recv_from(&mut got) {
                Ok((n, from)) if from == server => {
                    // The round trip by the monotonic clock: steady
                    // whatever happens to the time of day meanwhile.
                    let t4 = t1 + micros_of(sent.elapsed());
                    match answer(&got[..n], &query[40..48], t1, t4) {
                        Ok(Some(sample)) => return Ok(sample),
                        Ok(None) => {} // not ours
                        Err(e) => return Err(e),
                    }
                }
                Ok(_) => {}
                Err(e) if e.kind() == io::ErrorKind::TimedOut => break,
                Err(e) => return Err(e.description()),
            }
        }
    }
    Err("no answer")
}

/// A client request: version 4, mode 3 (client), the transmit time t1.
fn request(t1: DWord) -> [u8; 48] {
    let mut packet = [0u8; 48];
    packet[0] = (4 << 3) | 3;
    packet[40..48].copy_from_slice(&timestamp(t1));
    packet
}

/// What a server's answer says, None when it does not answer `sent` (our
/// transmit timestamp), an error when it does but will not serve.
fn answer(p: &[u8], sent: &[u8], t1: DWord, t4: DWord) -> Result<Option<Sample>, &'static str> {
    if p.len() < 48 || p[0] & 7 != 4 || p[24..32] != *sent {
        return Ok(None);
    }
    let stratum = p[1];
    if stratum == 0 {
        return Err("the server sent a kiss of death"); // RATE, DENY: go away
    }
    if p[0] >> 6 == 3 || stratum > 15 {
        return Err("the server is not synchronised");
    }
    let t2 = micros(&p[32..40]);
    let t3 = micros(&p[40..48]);
    if p[40..48] == [0; 8] {
        return Err("the server sent no time");
    }
    let offset = ((t2 - t1) + (t3 - t4)) / DWord::from(Word::new(2));
    let delay = (t4 - t1) - (t3 - t2);
    Ok(Some(Sample {
        offset,
        delay,
        stratum,
        refid: [p[12], p[13], p[14], p[15]],
    }))
}

/// A duration in µs.
fn micros_of(d: Duration) -> DWord {
    DWord::from(d.as_secs()) * DWord::from(MICROS) + DWord::from(d.subsec_micros())
}

/// The time of day in µs since the Unix epoch.
fn now() -> DWord {
    let t = SystemTime::now();
    DWord::from(t.unix_seconds()) * DWord::from(MICROS) + DWord::from(t.subsec_nanos() / Word::new(1000))
}

/// µs since the Unix epoch as an NTP timestamp: seconds since 1900 in 32
/// bits, then the fraction of a second in 32.
fn timestamp(us: DWord) -> [u8; 8] {
    let million = DWord::from(MICROS);
    // Rounded down, so that the fraction is never below 0.
    let (mut secs, mut part) = (us / million, us % million);
    if part < DWord::ZERO {
        secs = secs - DWord::ONE;
        part = part + million;
    }
    // A SystemTime's seconds are a word.
    let secs = (secs.to_word().unwrap_or(Word::ZERO) + NTP_UNIX).rem_euclid(TWO_32);
    // µs × 2^32 / 10^6 is µs × 4294.967296: in two parts, so that no
    // product outgrows a word.
    let part = part.words().1;
    let frac = part * Word::new(4294) + part * Word::new(967_296) / MICROS;
    let mut out = [0u8; 8];
    out[..4].copy_from_slice(&be32(secs));
    out[4..].copy_from_slice(&be32(frac));
    out
}

/// An NTP timestamp as µs since the Unix epoch. Its seconds wrap in
/// 2036; one with the top bit clear is taken to be after that (RFC 4330,
/// section 3), which holds until 2104.
fn micros(t: &[u8]) -> DWord {
    let secs = from_be(&t[..4]);
    let secs = if secs < Word::new(1 << 31) { secs + TWO_32 } else { secs };
    let million = DWord::from(MICROS);
    // The fraction's µs, rounded down: frac × 10^6 / 2^32.
    let frac = DWord::from(from_be(&t[4..8])) * million / DWord::from(TWO_32);
    DWord::from(secs - NTP_UNIX) * million + frac
}

/// Bytes, the highest first, as a number.
fn from_be(b: &[u8]) -> Word {
    b.iter().fold(Word::ZERO, |n, &b| n * Word::new(256) + Word::from(b))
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
