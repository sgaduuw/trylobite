// HTTP's dates and the log's, all UTC.

use ascii;
use trystd::env;
use trystd::text::next_word;
use trystd::time::Utc;

// 2026 began: a clock before this has not been set.
pub const CLOCK_SET: Word = 1767225600;

fn month_name(inout out: String, month: Word) {
    let names = "JanFebMarAprMayJunJulAugSepOctNovDec";
    out.append(names[3 * month - 3..3 * month]);
}

// Add `secs` as `Sun, 06 Nov 1994 08:49:37 GMT`.
pub fn write_http(inout out: String, secs: Word) {
    let t = Utc::of(secs);
    let days = "SunMonTueWedThuFriSat";
    write(inout out, "{}, {:02} ", days[3 * t.weekday..3 * t.weekday + 3], t.day);
    month_name(inout out, t.month);
    write(inout out, " {:04} {:02}:{:02}:{:02} GMT", t.year, t.hour, t.minute, t.second);
}

// Add `secs` as the Common Log Format has it: `15/Jan/2027:08:00:00 +0000`.
pub fn write_log(inout out: String, secs: Word) {
    let t = Utc::of(secs);
    write(inout out, "{:02}/", t.day);
    month_name(inout out, t.month);
    write(inout out, "/{:04}:{:02}:{:02}:{:02} +0000", t.year, t.hour, t.minute, t.second);
}

// The moment `s` gives, in any of HTTP's three forms: `write_http`'s,
// `Sunday, 06-Nov-94 08:49:37 GMT` (70 to 99 are 19xx) and
// `Sun Nov  6 08:49:37 1994`.
pub fn parse(s: [Tryte]) -> Option[Word] {
    let text = ascii::spaced(s);
    let s = text[..];
    let mut at = 0;
    let first = next_word(s, inout at)?;
    let second = next_word(s, inout at)?.of(s);
    let mut year = 0;
    let mut month = 0;
    let mut day = 0;
    let mut time = 0;
    if s[first.end - 1] != ',' {
        month = month_of(second)?;
        day = env::number(next_word(s, inout at)?.of(s), 10, 2)?;
        time = clock(next_word(s, inout at)?.of(s))?;
        year = digits(next_word(s, inout at)?.of(s), 4)?;
    } else {
        if second.len() == 9 && second[2] == '-' && second[6] == '-' {
            day = digits(second[..2], 2)?;
            month = month_of(second[3..6])?;
            let short = digits(second[7..], 2)?;
            year = short + (if short >= 70 { 1900 } else { 2000 });
        } else {
            day = digits(second, 2)?;
            month = month_of(next_word(s, inout at)?.of(s))?;
            year = digits(next_word(s, inout at)?.of(s), 4)?;
        }
        time = clock(next_word(s, inout at)?.of(s))?;
        if !next_word(s, inout at)?.of(s).same("GMT") {
            return None;
        }
    }
    if next_word(s, inout at).is_some() {
        return None;
    }
    let secs = days(year, month, day) * 86400 + time;
    // A day its month does not have comes out as one of the next.
    let back = Utc::of(secs);
    if back.day == day && back.month == month { Some(secs) } else { None }
}

// Exactly `n` digits.
fn digits(s: [Tryte], n: Word) -> Option[Word] {
    if s.len() == n { env::number(s, 10, n) } else { None }
}

fn month_of(s: [Tryte]) -> Option[Word] {
    let names = "janfebmaraprmayjunjulaugsepoctnovdec";
    for m in 1..13 {
        if ascii::is(s, names[3 * m - 3..3 * m]) {
            return Some(m);
        }
    }
    None
}

// The seconds into a day of `hh:mm:ss`.
fn clock(s: [Tryte]) -> Option[Word] {
    if s.len() != 8 || s[2] != ':' || s[5] != ':' {
        return None;
    }
    let hour = digits(s[..2], 2)?;
    let minute = digits(s[3..5], 2)?;
    let second = digits(s[6..], 2)?;
    if hour > 23 || minute > 59 || second > 59 {
        return None;
    }
    Some(hour * 3600 + minute * 60 + second)
}

// Days from 1970 to a date, its year 0 or more: Howard Hinnant's
// days_from_civil, `Utc::of`'s inverse, in years that begin in March.
fn days(year: Word, month: Word, day: Word) -> Word {
    let y = (if month <= 2 { year - 1 } else { year }) + 400; // so that / rounds down
    let yday = (153 * ((month + 9) % 12) + 2) / 5 + day - 1;
    y * 365 + y / 4 - y / 100 + y / 400 + yday - 719468 - 146097
}
