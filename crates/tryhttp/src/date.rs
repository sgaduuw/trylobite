//! HTTP dates, by days-from-civil arithmetic.
use trynum::Word;

/// 2026-01-01T00:00:00Z. A clock earlier than this has not been set.
pub const CLOCK_SET_W: Word = Word::new(1_767_225_600);

const DAYS: [&str; 7] = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
const MONTHS: [&str; 12] = [
    "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
];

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

/// Days since 1970-01-01 of a proleptic Gregorian date (month 1..=12).
fn days_from_civil_w(y: Word, m: Word, d: Word) -> Word {
    let w = Word::new;
    let y = if m <= w(2) { y - w(1) } else { y };
    let (era, yoe) = floor_div(y, w(400));
    let doy = (w(153) * (if m > w(2) { m - w(3) } else { m + w(9) }) + w(2)) / w(5) + d - w(1);
    let doe = yoe * w(365) + yoe / w(4) - yoe / w(100) + doy;
    era * w(146_097) + doe - w(719_468)
}

/// The inverse of [`days_from_civil_w`]: (year, month 1..=12, day).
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

/// `n` in decimal with zeros after its sign to fill `width` columns.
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

/// IMF-fixdate, UTC: `Sun, 06 Nov 1994 08:49:37 GMT`, given to `out` a
/// piece at a time.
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

/// The Common Log Format's time, UTC: `15/Jan/2027:08:00:00 +0000`,
/// given to `out` a piece at a time.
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

/// Exactly `digits` ASCII digits.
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

/// The seconds of a date and `hh:mm:ss`, if they make a time.
fn assemble_w(y: Word, m: Word, d: Word, time: &str) -> Option<Word> {
    let w = Word::new;
    let mut t = time.split(':');
    let (h, mi, s) = (
        num_w(t.next()?, 2)?,
        num_w(t.next()?, 2)?,
        num_w(t.next()?, 2)?,
    );
    let mut mdays = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31].map(Word::new);
    if is_leap_w(y) {
        mdays[1] = w(29);
    }
    let last = mdays[(m - w(1)).to_usize()?];
    if t.next().is_some() || h > w(23) || mi > w(59) || s > w(59) || d < w(1) || d > last {
        return None;
    }
    Some(days_from_civil_w(y, m, d) * w(86_400) + h * w(3600) + mi * w(60) + s)
}

/// IMF-fixdate, RFC 850 (two-digit years 70..=99 are 19xx, else 20xx)
/// and asctime.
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
    use alloc::string::String;

    fn http(t: i64) -> String {
        let mut s = String::new();
        http_date_w(Word::new(t), &mut |b: &[u8]| s.push_str(core::str::from_utf8(b).unwrap()));
        s
    }

    fn clf(t: i64) -> String {
        let mut s = String::new();
        clf_date_w(Word::new(t), &mut |b: &[u8]| s.push_str(core::str::from_utf8(b).unwrap()));
        s
    }

    fn parse(s: &str) -> Option<i64> {
        parse_http_date_w(s).map(Word::to_i64)
    }

    #[test]
    fn formats() {
        assert_eq!(http(784111777), "Sun, 06 Nov 1994 08:49:37 GMT");
        assert_eq!(http(951782400), "Tue, 29 Feb 2000 00:00:00 GMT");
        assert_eq!(http(0), "Thu, 01 Jan 1970 00:00:00 GMT");
        assert_eq!(http(-1), "Wed, 31 Dec 1969 23:59:59 GMT");
        assert_eq!(http(-62_135_596_800), "Mon, 01 Jan 0001 00:00:00 GMT");
        assert_eq!(http(253_402_300_799), "Fri, 31 Dec 9999 23:59:59 GMT");
        assert_eq!(http(253_402_300_800), "Sat, 01 Jan 10000 00:00:00 GMT");
    }

    #[test]
    fn clf_dates() {
        assert_eq!(clf(1_800_000_000), "15/Jan/2027:08:00:00 +0000");
        assert_eq!(clf(0), "01/Jan/1970:00:00:00 +0000");
        assert_eq!(clf(951_782_400), "29/Feb/2000:00:00:00 +0000");
        assert_eq!(clf(1_709_251_199), "29/Feb/2024:23:59:59 +0000");
        assert_eq!(clf(1_709_251_200), "01/Mar/2024:00:00:00 +0000");
        assert_eq!(clf(1_798_761_599), "31/Dec/2026:23:59:59 +0000");
        assert_eq!(clf(-1), "31/Dec/1969:23:59:59 +0000");
        // 2100 is not a leap year: February ends on the 28th.
        assert_eq!(clf(4_107_456_000), "28/Feb/2100:00:00:00 +0000");
        assert_eq!(clf(4_107_542_400), "01/Mar/2100:00:00:00 +0000");
        // Before the year 1: the year 0, then below it, zeros after the sign.
        assert_eq!(clf(-62_135_596_801), "31/Dec/0000:23:59:59 +0000");
        assert_eq!(clf(-62_167_219_201), "31/Dec/-001:23:59:59 +0000");
        assert_eq!(CLOCK_SET_W, Word::new(1_767_225_600));
        assert_eq!(clf(CLOCK_SET_W.to_i64()), "01/Jan/2026:00:00:00 +0000");
    }

    #[test]
    fn parses() {
        for s in [
            "Sun, 06 Nov 1994 08:49:37 GMT",
            "Sunday, 06-Nov-94 08:49:37 GMT",
            "Sun Nov  6 08:49:37 1994",
        ] {
            assert_eq!(parse(s), Some(784111777), "{s}");
        }
        assert_eq!(parse("Wednesday, 31-Dec-69 23:59:59 GMT"), Some(3_155_759_999));
        assert_eq!(parse("Thursday, 01-Jan-70 00:00:00 GMT"), Some(0));
        assert_eq!(parse("Sat, 01 Jan 0000 00:00:00 GMT"), Some(-62_167_219_200));
        assert_eq!(parse("Mon, 29 Feb 2100 00:00:00 GMT"), None);
        for s in [
            "",
            "yesterday",
            "Sun, 32 Nov 1994 08:49:37 GMT",
            "Sun, 06 Nov 1994 25:00:00 GMT",
            "Sun, 06 Nov 1994 08:49:37 UTC",
            "Sun, 06 Foo 1994 08:49:37 GMT",
            "Sun Nov +6 08:49:37 1994",
            "Sun Nov 006 08:49:37 1994",
            // Refused by its length, before its digits make a number.
            "Sun Nov 99999999999999999999 08:49:37 1994",
        ] {
            assert_eq!(parse(s), None, "{s}");
        }
    }

    #[test]
    fn round_trip() {
        for t in (-62_167_219_200..253_402_300_800i64).step_by(86_399 * 3_701) {
            assert_eq!(parse(&http(t)), Some(t), "{t}");
        }
    }
}
