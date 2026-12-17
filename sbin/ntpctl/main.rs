//! ntpctl [-s status|sources|all]: show what sbin/ntpd knows, as
//! OpenNTPD's ntpctl and ntpq -p do: whether the clock is set, from
//! which server, when it was last stepped and by how much, and for each
//! source its address, its own reference, stratum, when it last
//! answered, how often ntpd asks, which of the last 8 rounds it answered
//! (reach, in octal as ntpq shows it), the round trip and its offset.
//! The source the clock was last set from is marked *, and one that has
//! not answered for a round is marked ?. Without -s it shows all. It asks
//! ntpd over IPC (NTP_STATUS), so ntpd must be running: exit 1 if not.
//! In Rust, over trystd's sys.
#![no_std]

use trystd::io::Piece;
use trystd::io::form::{Left, Oct, Pad0, Right};
use trystd::prelude::*;
use trystd::sys::{self, Server, word};
use trystd::time::SystemTime;
use trynum::{B32, DWord, Word};

trystd::main!(run);

const USAGE: &str = "usage: ntpctl [-s status|sources|all]";
static NTP: Server = Server::new(b"ntp\0", sys::NTP_PROTOCOL);

fn run() -> Word {
    let args: Vec<&str> = env::args().skip(1).collect();
    let (status, sources) = match args.as_slice() {
        [] => (true, true),
        ["-s", "status"] => (true, false),
        ["-s", "sources" | "peers"] => (false, true),
        ["-s", "all"] => (true, true),
        _ => {
            esayln!(USAGE);
            return Word::new(2);
        }
    };
    let mut buf = vec![0u8; 4096];
    let args = [sys::len_w(buf.as_mut_ptr() as usize), sys::len_w(buf.len())];
    let n = match NTP.call_w(word::NTP_STATUS, &args) {
        Ok(n) => n.to_usize().unwrap_or(0).min(buf.len()),
        Err(_) => {
            esayln!("ntpctl: ntpd is not running");
            return Word::ONE;
        }
    };
    let text = core::str::from_utf8(&buf[..n]).unwrap_or("");
    let now = SystemTime::now().unix_seconds_w();
    let mut rows = Vec::new();
    let mut header: Option<Vec<&str>> = None;
    for line in text.lines() {
        let words: Vec<&str> = line.split(' ').collect();
        match words.first() {
            Some(&"server") if words.len() == 6 => header = Some(words),
            Some(&"source") if words.len() == 9 => rows.push(words),
            _ => {}
        }
    }
    let Some(h) = header else {
        esayln!("ntpctl: ntpd's answer made no sense");
        return Word::ONE;
    };
    let poll = word_of(h[2]) / Word::new(1_000_000); // ticks, about a million a second
    let answered = |r: &[&str]| word_of(r[3]) % Word::new(2) == Word::ONE;
    // A line at a time, written whole: the server's name may be long.
    let mut out = Vec::new();
    let mut put = |line: &mut Line| out.extend_from_slice(line.byte(b'\n').as_bytes());
    if status {
        let mut line = Line::new();
        let answering = rows.iter().filter(|r| answered(r)).count();
        let synced = if h[3] == "1" { "synced" } else { "unsynced" };
        say!(line; answering, "/", rows.len(), " sources answering, clock ", synced);
        if let Some(r) = rows.iter().find(|r| r[7] == "1") {
            say!(line; " to ", r[1]);
        }
        let at = word_of(h[4]);
        if at != Word::ZERO {
            say!(line; ", stepped ", Micros(number(h[5]), 6, "+"), " s ", Ago(now - at), " ago");
        }
        put(&mut line);
        put(say!(Line::new(); h[1], " asks every ", poll, " s"));
    }
    if sources {
        if status {
            put(&mut Line::new());
        }
        put(Line::new().str("  remote           refid            st  when  poll reach    delay ms   offset ms"));
        for r in &rows {
            let mark = if r[7] == "1" {
                "*"
            } else if !answered(r) {
                "?"
            } else {
                " "
            };
            let mut line = Line::new();
            say!(line; mark, " ", Left(r[1], 16), " ", Left(r[8], 16), " ");
            let when = word_of(r[4]);
            if when == Word::ZERO {
                say!(line; Right("-", 2), " ", Right("-", 5));
            } else {
                say!(line; Right(r[2], 2), " ", Right(Ago(now - when), 5));
            }
            let reach = B32::from_word(word_of(r[3])).unwrap_or_default();
            say!(line; " ", Right(poll, 5), "   ", Pad0(Oct(reach), 3), " ");
            if when == Word::ZERO {
                say!(line; Right("-", 11), " ", Right("-", 11));
            } else {
                say!(line; Right(Micros(number(r[6]), 3, ""), 11), " ", Right(Micros(number(r[5]), 3, "+"), 11));
            }
            put(&mut line);
        }
    }
    let mut stdout = io::stdout();
    let _ = stdout.write_all(&out).and_then(|()| stdout.flush());
    Word::ZERO
}

/// A whole number, perhaps negative; 0 for anything else.
fn number(text: &str) -> DWord {
    let (negative, digits) = match text.strip_prefix('-') {
        Some(rest) => (true, rest),
        None => (false, text),
    };
    // 24 digits stay within a double word.
    if digits.is_empty() || digits.len() > 24 || !digits.bytes().all(|b| b.is_ascii_digit()) {
        return DWord::ZERO;
    }
    let ten = DWord::from(Word::new(10));
    let n = digits.bytes().fold(DWord::ZERO, |n, b| n * ten + DWord::from(Word::from(b - b'0')));
    if negative { -n } else { n }
}

/// `number`, as a word: 0 past one.
fn word_of(text: &str) -> Word {
    number(text).to_word().unwrap_or(Word::ZERO)
}

/// How long ago, in the largest unit that fits, as ntpq: 42s, 17m, 3h, 2d.
struct Ago(Word);

impl Piece for Ago {
    fn emit_to(&self, line: &mut Line) {
        let secs = self.0.max(Word::ZERO);
        let (n, unit) = if secs < Word::new(120) {
            (secs, "s")
        } else if secs < Word::new(7200) {
            (secs / Word::new(60), "m")
        } else if secs < Word::new(172_800) {
            (secs / Word::new(3600), "h")
        } else {
            (secs / Word::new(86_400), "d")
        };
        say!(line; n, unit);
    }
}

/// µs in milliseconds (3 decimals) or seconds (6), a `-` before one
/// below 0 and `plus` before the rest.
struct Micros(DWord, usize, &'static str);

impl Piece for Micros {
    fn emit_to(&self, line: &mut Line) {
        let Micros(us, places, plus) = *self;
        let unit = DWord::from(Word::new(if places == 3 { 1000 } else { 1_000_000 }));
        let us = if us < DWord::ZERO {
            line.str("-");
            -us
        } else {
            line.str(plus);
            us
        };
        say!(line; us / unit, ".", Pad0((us % unit).words().1, places));
    }
}
