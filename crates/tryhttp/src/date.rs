//! HTTP dates, by days-from-civil arithmetic.
use alloc::format;
use alloc::string::String;
use trynum::Word;

/// 2026-01-01T00:00:00Z. A clock earlier than this has not been set.
pub const CLOCK_SET: i64 = 1_767_225_600;

const DAYS: [&str; 7] = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
const MONTHS: [&str; 12] = [
    "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
];

/// Days since 1970-01-01 of a proleptic Gregorian date (month 1..=12).
fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

/// The inverse of [`days_from_civil`]: (year, month 1..=12, day).
fn civil_from_days(z: i64) -> (i64, i64, i64) {
    let z = z + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    (yoe + era * 400 + i64::from(m <= 2), m, d)
}

/// IMF-fixdate, UTC: `Sun, 06 Nov 1994 08:49:37 GMT`.
pub fn http_date(secs: i64) -> String {
    let days = secs.div_euclid(86_400);
    let rem = secs.rem_euclid(86_400);
    let (y, m, d) = civil_from_days(days);
    format!(
        "{}, {:02} {} {:04} {:02}:{:02}:{:02} GMT",
        DAYS[(days + 4).rem_euclid(7) as usize],
        d,
        MONTHS[(m - 1) as usize],
        y,
        rem / 3600,
        rem % 3600 / 60,
        rem % 60
    )
}

/// The Common Log Format's time without its brackets, UTC:
/// `06/Nov/1994:08:49:37 +0000`.
pub fn clf_date(secs: i64) -> String {
    let rem = secs.rem_euclid(86_400);
    let (y, m, d) = civil_from_days(secs.div_euclid(86_400));
    format!(
        "{:02}/{}/{:04}:{:02}:{:02}:{:02} +0000",
        d,
        MONTHS[(m - 1) as usize],
        y,
        rem / 3600,
        rem % 3600 / 60,
        rem % 60
    )
}

/// A number of exactly `digits` ASCII digits. Added up by hand, as
/// `str::parse::<i64>` needs `llvm.smul.with.overflow.i64`, which
/// detrytus ll cannot translate yet.
fn num(s: &str, digits: usize) -> Option<i64> {
    if s.len() != digits || !s.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    Some(s.bytes().fold(0, |n, b| n * 10 + i64::from(b - b'0')))
}

fn month(s: &str) -> Option<i64> {
    MONTHS
        .iter()
        .position(|m| m.eq_ignore_ascii_case(s))
        .map(|i| i as i64 + 1)
}

fn is_leap(y: i64) -> bool {
    y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)
}

/// Seconds since the epoch of a validated date and `hh:mm:ss`.
fn assemble(y: i64, m: i64, d: i64, time: &str) -> Option<i64> {
    let mut t = time.split(':');
    let (h, mi, s) = (num(t.next()?, 2)?, num(t.next()?, 2)?, num(t.next()?, 2)?);
    let mdays = [
        31,
        if is_leap(y) { 29 } else { 28 },
        31,
        30,
        31,
        30,
        31,
        31,
        30,
        31,
        30,
        31,
    ];
    if t.next().is_some() || h > 23 || mi > 59 || s > 59 || d < 1 || d > mdays[(m - 1) as usize] {
        return None;
    }
    Some(days_from_civil(y, m, d) * 86_400 + h * 3600 + mi * 60 + s)
}

/// IMF-fixdate, RFC 850 (two-digit years 70..=99 are 19xx, else 20xx)
/// and asctime.
pub fn parse_http_date(s: &str) -> Option<i64> {
    let mut w = s.split_ascii_whitespace();
    let first = w.next()?;
    let (y, m, d, time);
    if first.ends_with(',') {
        let date = w.next()?;
        if date.contains('-') {
            // RFC 850: `06-Nov-94 08:49:37 GMT`
            let mut p = date.split('-');
            let (dd, mm, yy) = (p.next()?, p.next()?, num(p.next()?, 2)?);
            (d, m, y) = (
                num(dd, 2)?,
                month(mm)?,
                yy + if yy >= 70 { 1900 } else { 2000 },
            );
        } else {
            // IMF-fixdate: `06 Nov 1994 08:49:37 GMT`
            d = num(date, 2)?;
            m = month(w.next()?)?;
            y = num(w.next()?, 4)?;
        }
        time = w.next()?;
        if w.next()? != "GMT" {
            return None;
        }
    } else {
        // asctime: `Sun Nov  6 08:49:37 1994`
        m = month(w.next()?)?;
        let day = w.next().filter(|d| d.len() <= 2)?;
        d = num(day, day.len())?;
        time = w.next()?;
        y = num(w.next()?, 4)?;
    }
    if w.next().is_some() {
        return None;
    }
    assemble(y, m, d, time)
}

// The word forms (#221). Each has its own body, beside the i64 form it
// replaces, so that httpd is untouched until #223 moves it and deletes
// the i64 forms.

/// `CLOCK_SET` as a word, the type of `SystemTime::unix_seconds_w`.
pub const CLOCK_SET_W: Word = Word::new(1_767_225_600);

/// `a` divided by a positive `b`, rounded down, and what is left, 0 to
/// `b` - 1: `div_euclid` and `rem_euclid`. A word's `/` truncates.
fn floor_div(a: Word, b: Word) -> (Word, Word) {
    let (q, r) = (a / b, a % b);
    if r < Word::ZERO {
        (q - Word::ONE, r + b)
    } else {
        (q, r)
    }
}

/// [`days_from_civil`] in words.
fn days_from_civil_w(y: Word, m: Word, d: Word) -> Word {
    let w = Word::new;
    let y = if m <= w(2) { y - w(1) } else { y };
    let (era, yoe) = floor_div(y, w(400));
    let doy = (w(153) * (if m > w(2) { m - w(3) } else { m + w(9) }) + w(2)) / w(5) + d - w(1);
    let doe = yoe * w(365) + yoe / w(4) - yoe / w(100) + doy;
    era * w(146_097) + doe - w(719_468)
}

/// [`civil_from_days`] in words.
fn civil_from_days_w(z: Word) -> (Word, Word, Word) {
    let w = Word::new;
    let (era, doe) = floor_div(z + w(719_468), w(146_097));
    let yoe = (doe - doe / w(1460) + doe / w(36_524) - doe / w(146_096)) / w(365);
    let doy = doe - (w(365) * yoe + yoe / w(4) - yoe / w(100));
    let mp = (w(5) * doy + w(2)) / w(153);
    let d = doy - (w(153) * mp + w(2)) / w(5) + w(1);
    let m = if mp < w(10) { mp + w(3) } else { mp - w(9) };
    (
        yoe + era * w(400) + if m <= w(2) { w(1) } else { w(0) },
        m,
        d,
    )
}

/// `n` in decimal with zeros after its sign to fill `width` columns, as
/// `{:0width$}` writes an i64.
fn pad0<W: FnMut(&[u8])>(n: Word, width: usize, out: &mut W) {
    n.write_decimal(&mut |text: &[u8]| {
        let (sign, digits) = text.split_at(usize::from(text.first() == Some(&b'-')));
        out(sign);
        for _ in text.len()..width {
            out(b"0");
        }
        out(digits);
    });
}

/// A month's name, from its number 1..=12.
fn month_name(m: Word) -> &'static [u8] {
    MONTHS[(m - Word::ONE).to_usize().unwrap_or(0)].as_bytes()
}

/// `hh:mm:ss` of the seconds into a day.
fn clock<W: FnMut(&[u8])>(rem: Word, out: &mut W) {
    let (hour, minute) = (Word::new(3600), Word::new(60));
    pad0(rem / hour, 2, out);
    out(b":");
    pad0(rem % hour / minute, 2, out);
    out(b":");
    pad0(rem % minute, 2, out);
}

/// [`http_date`] of a word, given to `out` a piece at a time.
pub fn http_date_w<W: FnMut(&[u8])>(secs: Word, out: &mut W) {
    let (days, rem) = floor_div(secs, Word::new(86_400));
    let (y, m, d) = civil_from_days_w(days);
    let (_, weekday) = floor_div(days + Word::new(4), Word::new(7));
    out(DAYS[weekday.to_usize().unwrap_or(0)].as_bytes());
    out(b", ");
    pad0(d, 2, out);
    out(b" ");
    out(month_name(m));
    out(b" ");
    pad0(y, 4, out);
    out(b" ");
    clock(rem, out);
    out(b" GMT");
}

/// [`clf_date`] of a word, given to `out` a piece at a time.
pub fn clf_date_w<W: FnMut(&[u8])>(secs: Word, out: &mut W) {
    let (days, rem) = floor_div(secs, Word::new(86_400));
    let (y, m, d) = civil_from_days_w(days);
    pad0(d, 2, out);
    out(b"/");
    out(month_name(m));
    out(b"/");
    pad0(y, 4, out);
    out(b":");
    clock(rem, out);
    out(b" +0000");
}

/// [`num`] in words.
fn num_w(s: &str, digits: usize) -> Option<Word> {
    if s.len() != digits || !s.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    Some(
        s.bytes()
            .fold(Word::ZERO, |n, b| n * Word::new(10) + Word::from(b - b'0')),
    )
}

fn month_w(s: &str) -> Option<Word> {
    Word::from_usize(MONTHS.iter().position(|m| m.eq_ignore_ascii_case(s))? + 1)
}

fn is_leap_w(y: Word) -> bool {
    let w = Word::new;
    y % w(4) == w(0) && (y % w(100) != w(0) || y % w(400) == w(0))
}

/// [`assemble`] in words.
fn assemble_w(y: Word, m: Word, d: Word, time: &str) -> Option<Word> {
    let w = Word::new;
    let mut t = time.split(':');
    let (h, mi, s) = (
        num_w(t.next()?, 2)?,
        num_w(t.next()?, 2)?,
        num_w(t.next()?, 2)?,
    );
    let feb = if is_leap_w(y) { w(29) } else { w(28) };
    let mdays = [
        w(31),
        feb,
        w(31),
        w(30),
        w(31),
        w(30),
        w(31),
        w(31),
        w(30),
        w(31),
        w(30),
        w(31),
    ];
    let last = mdays[(m - w(1)).to_usize()?];
    if t.next().is_some() || h > w(23) || mi > w(59) || s > w(59) || d < w(1) || d > last {
        return None;
    }
    Some(days_from_civil_w(y, m, d) * w(86_400) + h * w(3600) + mi * w(60) + s)
}

/// [`parse_http_date`] in words.
pub fn parse_http_date_w(s: &str) -> Option<Word> {
    let mut w = s.split_ascii_whitespace();
    let first = w.next()?;
    let (y, m, d, time);
    if first.ends_with(',') {
        let date = w.next()?;
        if date.contains('-') {
            // RFC 850: `06-Nov-94 08:49:37 GMT`
            let mut p = date.split('-');
            let (dd, mm, yy) = (p.next()?, p.next()?, num_w(p.next()?, 2)?);
            let century = if yy >= Word::new(70) { 1900 } else { 2000 };
            (d, m, y) = (num_w(dd, 2)?, month_w(mm)?, yy + Word::new(century));
        } else {
            // IMF-fixdate: `06 Nov 1994 08:49:37 GMT`
            d = num_w(date, 2)?;
            m = month_w(w.next()?)?;
            y = num_w(w.next()?, 4)?;
        }
        time = w.next()?;
        if w.next()? != "GMT" {
            return None;
        }
    } else {
        // asctime: `Sun Nov  6 08:49:37 1994`
        m = month_w(w.next()?)?;
        let day = w.next().filter(|d| d.len() <= 2)?;
        d = num_w(day, day.len())?;
        time = w.next()?;
        y = num_w(w.next()?, 4)?;
    }
    if w.next().is_some() {
        return None;
    }
    assemble_w(y, m, d, time)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn formats() {
        assert_eq!(http_date(784111777), "Sun, 06 Nov 1994 08:49:37 GMT");
        assert_eq!(http_date(951782400), "Tue, 29 Feb 2000 00:00:00 GMT");
        assert_eq!(http_date(0), "Thu, 01 Jan 1970 00:00:00 GMT");
    }
    #[test]
    fn clf() {
        assert_eq!(clf_date(1_800_000_000), "15/Jan/2027:08:00:00 +0000");
        assert_eq!(clf_date(0), "01/Jan/1970:00:00:00 +0000");
        assert_eq!(clf_date(951_782_400), "29/Feb/2000:00:00:00 +0000");
        assert_eq!(clf_date(1_709_251_199), "29/Feb/2024:23:59:59 +0000");
        assert_eq!(clf_date(1_709_251_200), "01/Mar/2024:00:00:00 +0000");
        assert_eq!(clf_date(1_798_761_599), "31/Dec/2026:23:59:59 +0000");
        assert_eq!(clf_date(-1), "31/Dec/1969:23:59:59 +0000");
        // 2100 is not a leap year: February ends on the 28th.
        assert_eq!(clf_date(4_107_456_000), "28/Feb/2100:00:00:00 +0000");
        assert_eq!(clf_date(4_107_542_400), "01/Mar/2100:00:00:00 +0000");
    }
    #[test]
    fn parses() {
        for s in [
            "Sun, 06 Nov 1994 08:49:37 GMT",
            "Sunday, 06-Nov-94 08:49:37 GMT",
            "Sun Nov  6 08:49:37 1994",
        ] {
            assert_eq!(parse_http_date(s), Some(784111777), "{s}");
        }
        for s in [
            "",
            "yesterday",
            "Sun, 32 Nov 1994 08:49:37 GMT",
            "Sun, 06 Nov 1994 25:00:00 GMT",
            "Sun Nov +6 08:49:37 1994",
            "Sun Nov 006 08:49:37 1994",
            // Refused by its length, before its digits make a number.
            "Sun Nov 99999999999999999999 08:49:37 1994",
        ] {
            assert_eq!(parse_http_date(s), None);
        }
    }
    fn http_w(t: i64) -> String {
        let mut s = String::new();
        http_date_w(Word::new(t), &mut |b: &[u8]| {
            s.push_str(core::str::from_utf8(b).unwrap())
        });
        s
    }

    fn clf_w(t: i64) -> String {
        let mut s = String::new();
        clf_date_w(Word::new(t), &mut |b: &[u8]| {
            s.push_str(core::str::from_utf8(b).unwrap())
        });
        s
    }

    /// Seconds to hold the word forms to the i64 ones at: a step through
    /// 1970 to 2100, and the edges: just before 1970, the years 1 and 0
    /// and before them, past 9999, CLOCK_SET, and a word's two ends.
    fn edges() -> alloc::vec::Vec<i64> {
        let mut t: alloc::vec::Vec<i64> = (0..4_102_444_800).step_by(86_399 * 37).collect();
        t.extend([
            -1,
            -86_400,
            -86_401,
            -62_135_596_800, // 0001-01-01
            -62_135_596_801,
            -62_167_219_200, // 0000-01-01
            -62_167_219_201,
            -100_000_000_000,
            253_402_300_799, // 9999-12-31T23:59:59
            253_402_300_800,
            CLOCK_SET,
            Word::MAX.to_i64(),
            Word::MIN.to_i64(),
        ]);
        t
    }

    #[test]
    fn word_forms_write_what_the_i64_forms_write() {
        assert_eq!(CLOCK_SET_W, Word::new(CLOCK_SET));
        for t in edges() {
            assert_eq!(http_w(t), http_date(t), "{t}");
            assert_eq!(clf_w(t), clf_date(t), "{t}");
        }
    }

    #[test]
    fn the_word_parse_reads_what_the_i64_parse_reads() {
        let mut texts: alloc::vec::Vec<String> = [
            "Sun, 06 Nov 1994 08:49:37 GMT",
            "Sunday, 06-Nov-94 08:49:37 GMT",
            "Thursday, 01-Jan-70 00:00:00 GMT",
            "Wednesday, 31-Dec-69 23:59:59 GMT",
            "Sun Nov  6 08:49:37 1994",
            "Sat, 01 Jan 0000 00:00:00 GMT",
            "Wed, 01 Mar 0000 00:00:00 GMT",
            "Tue, 29 Feb 2000 00:00:00 GMT",
            "Mon, 29 Feb 2100 00:00:00 GMT",
            "Fri, 31 Dec 9999 23:59:59 GMT",
            "",
            "yesterday",
            "Sun, 32 Nov 1994 08:49:37 GMT",
            "Sun, 06 Nov 1994 25:00:00 GMT",
            "Sun, 06 Nov 1994 08:49:37 UTC",
            "Sun, 06 Foo 1994 08:49:37 GMT",
            "Sun Nov +6 08:49:37 1994",
            "Sun Nov 006 08:49:37 1994",
            "Sun Nov 99999999999999999999 08:49:37 1994",
        ]
        .map(String::from)
        .into();
        texts.extend(edges().into_iter().map(http_date).filter(|s| s.len() == 29));
        for s in texts {
            assert_eq!(
                parse_http_date_w(&s),
                parse_http_date(&s).map(Word::new),
                "{s}"
            );
        }
    }

    #[test]
    fn round_trip() {
        for t in (0..4_102_444_800i64).step_by(86_399 * 37) {
            assert_eq!(parse_http_date(&http_date(t)), Some(t));
        }
    }
}
