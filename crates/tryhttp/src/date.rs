//! HTTP dates, by days-from-civil arithmetic.
use alloc::format;
use alloc::string::String;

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
    #[test]
    fn round_trip() {
        for t in (0..4_102_444_800i64).step_by(86_399 * 37) {
            assert_eq!(parse_http_date(&http_date(t)), Some(t));
        }
    }
}
