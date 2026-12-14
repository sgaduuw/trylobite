//! date [-u] [-d @SECONDS] [+FORMAT]: the time of day, from the
//! machine's real-time clock, in UTC (trylobite has no time zones, so
//! -u changes nothing). -d @SECONDS shows that moment instead, seconds
//! since 1970-01-01 00:00:00 UTC (at most 12 digits). FORMAT is as Unix's date and strftime:
//! %Y %y %m %d %e %j %H %M %S %s %a %b %F %T %Z %n %t %%. Without one
//! it is "%a %b %e %H:%M:%S %Z %Y", as Unix's date prints in the C
//! locale. In Rust, over trystd's time.
#![no_std]

use trynum::Word;
use trystd::io::Piece;
use trystd::io::form::{Pad0, Right};
use trystd::prelude::*;
use trystd::time::{MONTHS, SystemTime, Utc, WEEKDAYS};

trystd::main!(run);

const DEFAULT: &str = "%a %b %e %H:%M:%S %Z %Y";

fn run() -> Word {
    let mut format = DEFAULT;
    let mut at: Option<Word> = None;
    let mut args = env::args().skip(1);
    while let Some(arg) = args.next() {
        if arg == "-u" {
            continue;
        } else if arg == "-d" {
            match args.next().and_then(|a| a.strip_prefix('@')).and_then(seconds) {
                Some(n) => at = Some(n),
                None => return usage(),
            }
        } else if let Some(f) = arg.strip_prefix('+') {
            format = f;
        } else {
            return usage();
        }
    }
    let secs = at.unwrap_or_else(|| SystemTime::now().unix_seconds_w());
    // Written whole, not through a Line: a FORMAT can make more than a
    // Line holds.
    let mut said = render(format, secs);
    said.push(b'\n');
    let mut out = io::stdout();
    let _ = out.write_all(&said).and_then(|()| out.flush());
    Word::ZERO
}

/// A whole number of seconds, perhaps negative: at most 12 digits, so
/// it stays within a word (str::parse::<i64> needs an overflow check
/// detrytus ll does not translate yet).
fn seconds(text: &str) -> Option<Word> {
    let (negative, digits) = match text.strip_prefix('-') {
        Some(rest) => (true, rest),
        None => (false, text),
    };
    if digits.is_empty() || digits.len() > 12 || !digits.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let n = digits.bytes().fold(Word::ZERO, |n, b| n * Word::new(10) + Word::from(b - b'0'));
    Some(if negative { -n } else { n })
}

fn usage() -> Word {
    esayln!("usage: date [-u] [-d @SECONDS] [+FORMAT]");
    Word::new(2)
}

/// Add `piece` as a Line writes it.
fn put<P: Piece>(out: &mut Vec<u8>, piece: P) {
    out.extend_from_slice(Line::new().emit(piece).as_bytes());
}

/// FORMAT with each %-conversion replaced by its part of `secs`. FORMAT
/// is taken a byte at a time: a % and its letter are ASCII, and any
/// other byte, of a code point past ASCII too, is kept as it is.
fn render(format: &str, secs: Word) -> Vec<u8> {
    let t = Utc::from_unix_w(secs);
    let hundred = Word::new(100);
    let mut out = Vec::new();
    let mut bytes = format.bytes();
    while let Some(c) = bytes.next() {
        if c != b'%' {
            out.push(c);
            continue;
        }
        match bytes.next() {
            Some(b'Y') => put(&mut out, t.year_w()),
            Some(b'y') => put(&mut out, Pad0((t.year_w() % hundred + hundred) % hundred, 2)),
            Some(b'm') => put(&mut out, Pad0(t.month_w(), 2)),
            Some(b'd') => put(&mut out, Pad0(t.day_w(), 2)),
            Some(b'e') => put(&mut out, Right(t.day_w(), 2)),
            Some(b'j') => put(&mut out, Pad0(t.yday_w(), 3)),
            Some(b'H') => put(&mut out, Pad0(t.hour_w(), 2)),
            Some(b'M') => put(&mut out, Pad0(t.minute_w(), 2)),
            Some(b'S') => put(&mut out, Pad0(t.second_w(), 2)),
            Some(b's') => put(&mut out, secs),
            Some(b'a') => put(&mut out, t.weekday_w().to_usize().and_then(|d| WEEKDAYS.get(d)).copied().unwrap_or("?")),
            Some(b'b') => put(&mut out, t.month_w().to_usize().and_then(|m| MONTHS.get(m - 1)).copied().unwrap_or("?")),
            Some(b'F') => {
                put(&mut out, t.year_w());
                put(&mut out, "-");
                put(&mut out, Pad0(t.month_w(), 2));
                put(&mut out, "-");
                put(&mut out, Pad0(t.day_w(), 2));
            }
            Some(b'T') => {
                put(&mut out, Pad0(t.hour_w(), 2));
                put(&mut out, ":");
                put(&mut out, Pad0(t.minute_w(), 2));
                put(&mut out, ":");
                put(&mut out, Pad0(t.second_w(), 2));
            }
            Some(b'Z') => out.extend_from_slice(b"UTC"),
            Some(b'n') => out.push(b'\n'),
            Some(b't') => out.push(b'\t'),
            Some(b'%') => out.push(b'%'),
            // Unknown, or a lone % at the end: kept as written.
            Some(other) => out.extend_from_slice(&[b'%', other]),
            None => out.push(b'%'),
        }
    }
    out
}
