//! Time, as std's `time`: `Instant` reads the machine's monotonic clock
//! (SYS_MONOTONIC), for measuring how long something takes;
//! `SystemTime::now()` reads the time of day (SYS_CLOCK), and
//! `duration_since` measures from `UNIX_EPOCH` or any other moment.
//! `step_clock_w` moves the time of day, for sbin/ntpd.
//!
//! The time of day jumps when it is stepped; an `Instant` does not: it
//! counts real time since the machine started, steadily, to the
//! nanosecond. (The time CSR, `sys::ticks()`, is steady too, but counts
//! steps of the machine, not seconds.) Where trylobite differs: there
//! is a calendar, `Utc`, which std leaves to crates, so that tools such
//! as bin/date need not each carry one, and `uptime()`. There are no
//! time zones: everything is UTC.

use core::fmt;

use trynum::{DWord, Word};

use crate::sys::{self, word};

/// A span of time, as std's `Duration`, in words: whole seconds and
/// the nanoseconds past them, 0 to 999,999,999. Never negative. Where
/// std takes and gives a `u64` or a `u32`, this takes and gives a word:
/// some 120,000 years of seconds, or 3,812 seconds of nanoseconds.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Default)]
#[cfg_attr(test, derive(Debug))]
pub struct Duration {
    secs: Word,
    nanos: Word, // 0 ..= 999,999,999
}

impl Duration {
    pub const ZERO: Duration = Duration { secs: Word::ZERO, nanos: Word::ZERO };
    pub const MAX: Duration = Duration { secs: Word::MAX, nanos: Word::new(999_999_999) };

    /// `secs` seconds and `nanos` nanoseconds, the whole seconds of
    /// `nanos` carried into `secs`, as std's. Panics if that is past
    /// `MAX` or below zero.
    pub fn new(secs: Word, nanos: Word) -> Duration {
        let (mut carry, mut nanos) = (nanos / NANOS_W, nanos % NANOS_W);
        if nanos < Word::ZERO {
            carry = carry - Word::ONE;
            nanos = nanos + NANOS_W;
        }
        match secs.checked_add(carry) {
            Some(secs) if secs >= Word::ZERO => Duration { secs, nanos },
            _ => panic!("overflow in Duration::new"),
        }
    }

    /// Panics if `secs` is below zero; in a const, a compile error.
    pub const fn from_secs(secs: Word) -> Duration {
        if secs.to_i64() < 0 {
            panic!("overflow in Duration::from_secs");
        }
        Duration { secs, nanos: Word::ZERO }
    }

    pub fn from_millis(millis: Word) -> Duration {
        let k = Word::new(1_000);
        Duration::new(millis / k, millis % k * Word::new(1_000_000))
    }

    pub fn from_micros(micros: Word) -> Duration {
        let k = Word::new(1_000_000);
        Duration::new(micros / k, micros % k * Word::new(1_000))
    }

    pub fn from_nanos(nanos: Word) -> Duration {
        Duration::new(Word::ZERO, nanos)
    }

    pub fn is_zero(&self) -> bool {
        *self == Duration::ZERO
    }

    /// The whole seconds.
    pub fn as_secs(&self) -> Word {
        self.secs
    }

    /// The nanoseconds past `as_secs`.
    pub fn subsec_nanos(&self) -> Word {
        self.nanos
    }

    /// The whole microseconds past `as_secs`.
    pub fn subsec_micros(&self) -> Word {
        self.nanos / Word::new(1_000)
    }

    pub fn checked_add(self, d: Duration) -> Option<Duration> {
        let mut secs = self.secs.checked_add(d.secs)?;
        let mut nanos = self.nanos + d.nanos;
        if nanos >= NANOS_W {
            nanos = nanos - NANOS_W;
            secs = secs.checked_add(Word::ONE)?;
        }
        Some(Duration { secs, nanos })
    }

    /// None if `d` is the longer.
    pub fn checked_sub(self, d: Duration) -> Option<Duration> {
        let mut secs = self.secs - d.secs; // both at least 0: no overflow
        let mut nanos = self.nanos - d.nanos;
        if nanos < Word::ZERO {
            nanos = nanos + NANOS_W;
            secs = secs.checked_sub(Word::ONE)?; // -MAX less one would wrap
        }
        (secs >= Word::ZERO).then_some(Duration { secs, nanos })
    }
}

impl core::ops::Add for Duration {
    type Output = Duration;
    fn add(self, d: Duration) -> Duration {
        self.checked_add(d).expect("overflow when adding durations")
    }
}

impl core::ops::Sub for Duration {
    type Output = Duration;
    fn sub(self, d: Duration) -> Duration {
        self.checked_sub(d).expect("overflow when subtracting durations")
    }
}

/// A moment on the machine's monotonic clock, which only moves forward,
/// at the rate real time passes, whatever is done to the time of day.
/// Instants are only good for comparing with one another: `elapsed`,
/// `duration_since`, and adding or taking away a `Duration`.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
#[cfg_attr(test, derive(Debug))]
pub struct Instant(Duration); // since the machine started

impl Instant {
    /// Now, to the nanosecond.
    pub fn now() -> Instant {
        let secs = sys::call_w(word::SYS_MONOTONIC, &[]);
        Instant(Duration { secs, nanos: sys::more_w(0) })
    }

    /// How long after `earlier` this is; zero if `earlier` is later, as
    /// std does.
    pub fn duration_since(&self, earlier: Instant) -> Duration {
        self.checked_duration_since(earlier).unwrap_or(Duration::ZERO)
    }

    /// How long after `earlier` this is, None if `earlier` is later.
    pub fn checked_duration_since(&self, earlier: Instant) -> Option<Duration> {
        self.0.checked_sub(earlier.0)
    }

    /// The same as `duration_since`.
    pub fn saturating_duration_since(&self, earlier: Instant) -> Duration {
        self.duration_since(earlier)
    }

    /// How long ago this was.
    pub fn elapsed(&self) -> Duration {
        Instant::now().duration_since(*self)
    }

    pub fn checked_add(&self, d: Duration) -> Option<Instant> {
        self.0.checked_add(d).map(Instant)
    }

    /// None for a moment before the machine started.
    pub fn checked_sub(&self, d: Duration) -> Option<Instant> {
        self.0.checked_sub(d).map(Instant)
    }
}

impl core::ops::Add<Duration> for Instant {
    type Output = Instant;
    fn add(self, d: Duration) -> Instant {
        self.checked_add(d).expect("overflow when adding duration to instant")
    }
}

impl core::ops::AddAssign<Duration> for Instant {
    fn add_assign(&mut self, d: Duration) {
        *self = *self + d;
    }
}

impl core::ops::Sub<Duration> for Instant {
    type Output = Instant;
    fn sub(self, d: Duration) -> Instant {
        self.checked_sub(d).expect("overflow when subtracting duration from instant")
    }
}

impl core::ops::SubAssign<Duration> for Instant {
    fn sub_assign(&mut self, d: Duration) {
        *self = *self - d;
    }
}

impl core::ops::Sub<Instant> for Instant {
    type Output = Duration;
    fn sub(self, earlier: Instant) -> Duration {
        self.duration_since(earlier)
    }
}

/// How long the machine has run: the monotonic clock's reading, which
/// starts with it. (Not in std.)
pub fn uptime() -> Duration {
    Instant::now().0
}

/// A moment in wall-clock time: seconds and nanoseconds since the Unix
/// epoch, which may be negative for a moment before it.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
#[cfg_attr(test, derive(Debug))]
pub struct SystemTime {
    secs: Word,
    nanos: Word, // 0 ..= 999,999,999, past secs
}

/// 1970-01-01 00:00:00 UTC.
pub const UNIX_EPOCH: SystemTime = SystemTime { secs: Word::ZERO, nanos: Word::ZERO };

/// An i64 of seconds as a word: past one, its nearest end.
fn clamp(s: i64) -> Word {
    Word::from_i64(s).unwrap_or(if s < 0 { Word::MIN } else { Word::MAX })
}

/// `duration_since` asked about a later moment: how much later it is.
#[derive(Clone)]
#[cfg_attr(test, derive(Debug))]
pub struct SystemTimeError(Duration);

impl SystemTimeError {
    pub fn duration(&self) -> Duration {
        self.0
    }
}

impl fmt::Display for SystemTimeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("second time provided was later than self")
    }
}

impl SystemTime {
    pub const UNIX_EPOCH: SystemTime = UNIX_EPOCH;

    /// Now, to the microsecond, from the real-time clock.
    pub fn now() -> SystemTime {
        let secs = sys::call_w(word::SYS_CLOCK, &[]);
        SystemTime { secs, nanos: sys::more_w(0) * Word::new(1000) }
    }

    /// Whole seconds since the Unix epoch, rounded down: what a Unix
    /// `time()` says. (Not in std, where this takes `duration_since`.)
    pub fn unix_seconds(&self) -> i64 {
        self.secs.to_i64()
    }

    /// The moment `secs` whole seconds after the Unix epoch.
    pub fn from_unix_seconds(secs: i64) -> SystemTime {
        SystemTime::from_unix_seconds_w(clamp(secs))
    }

    /// The moment `secs` seconds and `nanos` nanoseconds after the
    /// epoch, as the file server keeps times.
    pub fn from_unix_parts(secs: i64, nanos: u32) -> SystemTime {
        SystemTime::from_unix_parts_w(clamp(secs), Word::new(nanos.into()))
    }

    /// The nanoseconds past `unix_seconds`.
    pub fn subsec_nanos(&self) -> u32 {
        self.nanos.to_u32().unwrap_or(0)
    }

    /// How long after `earlier` this is, or, if `earlier` is the later
    /// one, an error holding how much later.
    pub fn duration_since(&self, earlier: SystemTime) -> Result<Duration, SystemTimeError> {
        if *self >= earlier {
            Ok(between(earlier, *self))
        } else {
            Err(SystemTimeError(between(*self, earlier)))
        }
    }

    /// How long ago this was.
    pub fn elapsed(&self) -> Result<Duration, SystemTimeError> {
        SystemTime::now().duration_since(*self)
    }

    pub fn checked_add(&self, d: Duration) -> Option<SystemTime> {
        let mut secs = self.secs.checked_add(d.secs)?;
        let mut nanos = self.nanos + d.nanos;
        if nanos >= NANOS_W {
            nanos = nanos - NANOS_W;
            secs = secs.checked_add(Word::ONE)?;
        }
        Some(SystemTime { secs, nanos })
    }

    pub fn checked_sub(&self, d: Duration) -> Option<SystemTime> {
        let mut secs = self.secs.checked_sub(d.secs)?;
        let mut nanos = self.nanos - d.nanos;
        if nanos < Word::ZERO {
            nanos = nanos + NANOS_W;
            secs = secs.checked_sub(Word::ONE)?;
        }
        Some(SystemTime { secs, nanos })
    }
}

/// From `a` to `b`, `b` not earlier.
fn between(a: SystemTime, b: SystemTime) -> Duration {
    // Borrow first: a span can fit a word of seconds only after it.
    let (mut end, mut nanos) = (b.secs, b.nanos - a.nanos);
    if nanos < Word::ZERO {
        nanos = nanos + NANOS_W;
        end = end - Word::ONE; // still a.secs or later: b is not earlier
    }
    // Past a word of seconds, the longest a Duration holds.
    let Some(secs) = end.checked_sub(a.secs) else {
        return Duration::MAX;
    };
    Duration { secs, nanos }
}

impl core::ops::Add<Duration> for SystemTime {
    type Output = SystemTime;
    fn add(self, d: Duration) -> SystemTime {
        self.checked_add(d).expect("overflow when adding duration to instant")
    }
}

impl core::ops::Sub<Duration> for SystemTime {
    type Output = SystemTime;
    fn sub(self, d: Duration) -> SystemTime {
        self.checked_sub(d).expect("overflow when subtracting duration from instant")
    }
}

/// A moment on the calendar, in UTC: the proleptic Gregorian calendar,
/// as Unix time counts it (every day 86,400 seconds, no leap seconds).
#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
pub struct Utc {
    pub year: i64,
    /// 1 to 12.
    pub month: u32,
    /// 1 to 31.
    pub day: u32,
    pub hour: u32,
    pub minute: u32,
    pub second: u32,
    /// 0 (Sunday) to 6 (Saturday).
    pub weekday: u32,
    /// The day of the year, 1 to 366.
    pub yday: u32,
}

/// Day names and month names, three letters each, as C's asctime.
pub const WEEKDAYS: [&str; 7] = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
pub const MONTHS: [&str; 12] =
    ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

impl Utc {
    /// The calendar moment `secs` seconds after the Unix epoch.
    pub fn from_unix(secs: i64) -> Utc {
        let days = secs.div_euclid(86_400);
        let rest = secs.rem_euclid(86_400) as u32;
        let (year, month, day) = civil_from_days(days);
        let yday = (days - days_from_civil(year, 1, 1)) as u32 + 1;
        Utc {
            year,
            month,
            day,
            hour: rest / 3600,
            minute: rest / 60 % 60,
            second: rest % 60,
            weekday: (days + 4).rem_euclid(7) as u32, // 1970-01-01 was a Thursday
            yday,
        }
    }

    /// The calendar moment of `t`, its fraction of a second dropped.
    pub fn from_system_time(t: SystemTime) -> Utc {
        Utc::from_unix(t.secs.to_i64())
    }

    /// Back to seconds since the Unix epoch.
    pub fn to_unix(&self) -> i64 {
        days_from_civil(self.year, self.month, self.day) * 86_400
            + (self.hour * 3600 + self.minute * 60 + self.second) as i64
    }
}

/// Days since 1970-01-01 to a date, and back: Howard Hinnant's
/// algorithms, which count in 400-year eras of 146,097 days.
fn civil_from_days(days: i64) -> (i64, u32, u32) {
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097); // 0 ..= 146,096
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365; // 0 ..= 399
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100); // 0 ..= 365, from March
    let mp = (5 * doy + 2) / 153; // 0 ..= 11, March first
    let day = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let month = if mp < 10 { mp + 3 } else { mp - 9 } as u32;
    let year = yoe + era * 400 + if month <= 2 { 1 } else { 0 };
    (year, month, day)
}

fn days_from_civil(year: i64, month: u32, day: u32) -> i64 {
    let y = if month <= 2 { year - 1 } else { year };
    let era = y.div_euclid(400);
    let yoe = y.rem_euclid(400);
    let m = month as i64;
    let mp = if m > 2 { m - 3 } else { m + 9 };
    let doy = (153 * mp + 2) / 5 + day as i64 - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

// --- words (#221) -------------------------------------------------------------
//
// The `_w` forms take and give trynum's types. They sit beside the forms
// above, which stay until their last caller goes (PR 8); a SystemTime
// keeps words, and the forms above convert.

/// A billion: nanoseconds in a second.
const NANOS_W: Word = Word::new(1_000_000_000);

impl SystemTime {
    /// `unix_seconds` as a word.
    /// Every time the clock or a `_w` form gives is one; past a word,
    /// the nearest end of it.
    pub fn unix_seconds_w(&self) -> Word {
        self.secs
    }

    /// `from_unix_seconds` with a word.
    pub fn from_unix_seconds_w(secs: Word) -> SystemTime {
        SystemTime { secs, nanos: Word::ZERO }
    }

    /// `from_unix_parts` with words. Nanoseconds outside 0 to
    /// 999,999,999 carry into the seconds, either way.
    pub fn from_unix_parts_w(secs: Word, nanos: Word) -> SystemTime {
        let (mut carry, mut rest) = (nanos / NANOS_W, nanos % NANOS_W);
        if rest < Word::ZERO {
            carry = carry - Word::ONE;
            rest = rest + NANOS_W;
        }
        // A carry past a word's end stops there.
        let secs = secs.checked_add(carry).unwrap_or(if carry < Word::ZERO { Word::MIN } else { Word::MAX });
        SystemTime { secs, nanos: rest }
    }

    /// `subsec_nanos` as a word.
    pub fn subsec_nanos_w(&self) -> Word {
        self.nanos
    }
}

/// Move the time of day by `micros` microseconds, later when positive
/// (SYS_STEPCLOCK): a double word, for a word of microseconds is only
/// 44 days, and a clock not yet set is off by decades. Not in std, which
/// cannot set the clock. Only a process init started may
/// (PermissionDenied for the rest): the servers and the programs
/// /etc/init names, such as sbin/ntpd.
pub fn step_clock_w(micros: DWord) -> crate::io::Result<()> {
    let million = DWord::from(Word::new(1_000_000));
    // Both toward 0, so of one sign, as the kernel takes them.
    let (secs, us) = (micros / million, micros % million);
    let secs = secs.to_word().ok_or_else(|| crate::io::Error::from_raw_w(word::E_INVAL))?;
    sys::check_w(sys::call_w(word::SYS_STEPCLOCK, &[secs, us.words().1])).map(|_| ())
}

impl Utc {
    /// `from_unix` with a word.
    pub fn from_unix_w(secs: Word) -> Utc {
        Utc::from_unix(secs.to_i64())
    }

    /// `to_unix` as a word, as `unix_seconds_w`.
    pub fn to_unix_w(&self) -> Word {
        SystemTime::from_unix_seconds(self.to_unix()).unix_seconds_w()
    }

    /// The year as a word, as `unix_seconds_w`: any year of a word's
    /// seconds is one.
    pub fn year_w(&self) -> Word {
        SystemTime::from_unix_seconds(self.year).unix_seconds_w()
    }

    /// The month, 1 to 12, as a word.
    pub fn month_w(&self) -> Word {
        Word::new(self.month.into())
    }

    /// The day of the month, 1 to 31, as a word.
    pub fn day_w(&self) -> Word {
        Word::new(self.day.into())
    }

    pub fn hour_w(&self) -> Word {
        Word::new(self.hour.into())
    }

    pub fn minute_w(&self) -> Word {
        Word::new(self.minute.into())
    }

    pub fn second_w(&self) -> Word {
        Word::new(self.second.into())
    }

    /// 0 (Sunday) to 6, as a word.
    pub fn weekday_w(&self) -> Word {
        Word::new(self.weekday.into())
    }

    /// The day of the year, 1 to 366, as a word.
    pub fn yday_w(&self) -> Word {
        Word::new(self.yday.into())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    // Durations as (seconds, nanoseconds), through these five, so that
    // the pins below hold whatever Duration keeps inside.
    fn new(secs: i64, nanos: i64) -> Duration {
        Duration::new(Word::new(secs), Word::new(nanos))
    }

    fn micros(n: i64) -> Duration {
        Duration::from_micros(Word::new(n))
    }

    fn millis(n: i64) -> Duration {
        Duration::from_millis(Word::new(n))
    }

    fn parts(d: Duration) -> (i64, i64) {
        (d.as_secs().to_i64(), d.subsec_nanos().to_i64())
    }

    fn subsec_micros(d: Duration) -> i64 {
        d.subsec_micros().to_i64()
    }

    #[test]
    fn new_carries_nanoseconds_into_seconds() {
        assert_eq!(parts(new(5, 1_500_000_000)), (6, 500_000_000));
        assert_eq!(parts(new(1, 2_000_000_000)), (3, 0));
        assert_eq!(parts(new(0, 999_999_999)), (0, 999_999_999));
    }

    #[test]
    fn from_a_count_splits_at_the_second() {
        assert_eq!(parts(micros(1_500_000)), (1, 500_000_000));
        assert_eq!(parts(micros(999_999)), (0, 999_999_000));
        assert_eq!(parts(millis(1_100)), (1, 100_000_000));
        assert_eq!(parts(Duration::from_secs(Word::new(86_400))), (86_400, 0));
        assert_eq!(parts(Duration::from_nanos(Word::new(1_000_000_001))), (1, 1));
    }

    #[test]
    fn subsec_parts_cut_toward_zero() {
        assert_eq!(subsec_micros(new(2, 1_999)), 1);
        assert_eq!(subsec_micros(new(2, 999)), 0);
    }

    #[test]
    fn adding_and_taking_away_carry_and_borrow() {
        assert_eq!(parts(new(1, 600_000_000) + new(0, 500_000_000)), (2, 100_000_000));
        assert_eq!(parts(new(2, 100_000_000) - new(0, 500_000_000)), (1, 600_000_000));
        assert!(new(0, 1).checked_sub(new(0, 2)).is_none());
        assert!(Duration::MAX.checked_add(new(0, 1)).is_none());
        assert!(new(1, 0) > new(0, 999_999_999));
        assert!(Duration::ZERO.is_zero() && !new(0, 1).is_zero());
    }

    /// A longer duration taken away is None, the borrow included: from
    /// zero, MAX's seconds and one nanosecond more than there is.
    #[test]
    fn taking_away_the_most_from_zero_is_none() {
        assert!(Duration::ZERO.checked_sub(Duration::MAX).is_none());
        assert!(new(0, 5).checked_sub(new(Word::MAX.to_i64(), 6)).is_none());
    }

    // Past std's: a word can be below zero, which a Duration cannot.

    #[test]
    fn new_borrows_for_negative_nanoseconds() {
        assert_eq!(parts(new(2, -1)), (1, 999_999_999));
        assert_eq!(parts(new(2, -1_000_000_001)), (0, 999_999_999));
        assert_eq!(parts(micros(-1 + 2_000_000)), (1, 999_999_000));
    }

    #[test]
    #[should_panic(expected = "overflow in Duration::new")]
    fn new_below_zero_panics() {
        millis(-1);
    }

    #[test]
    #[should_panic(expected = "overflow in Duration::from_secs")]
    fn from_secs_below_zero_panics() {
        Duration::from_secs(Word::new(-1));
    }

    #[test]
    #[should_panic(expected = "overflow in Duration::new")]
    fn new_past_the_most_panics() {
        new(Word::MAX.to_i64(), 1_000_000_000);
    }

    // SystemTimes as (seconds, nanoseconds) since the epoch.
    fn at(secs: Word, nanos: i64) -> SystemTime {
        SystemTime::from_unix_parts_w(secs, Word::new(nanos))
    }

    fn since_epoch(t: SystemTime) -> (i64, i64) {
        (t.unix_seconds_w().to_i64(), t.subsec_nanos_w().to_i64())
    }

    /// A SystemTime is a word of seconds: past either end, adding or
    /// taking away is None, as a Duration's is.
    #[test]
    fn a_system_time_ends_at_a_word() {
        assert!(at(Word::MAX, 999_999_999).checked_add(new(0, 1)).is_none());
        assert!(at(Word::MIN, 0).checked_sub(new(0, 1)).is_none());
        let max = Word::MAX.to_i64();
        assert_eq!(since_epoch(at(Word::MAX, 0) - new(1, 1)), (max - 2, 999_999_999));
        // An i64 past a word is kept as the nearest end, not only shown so.
        assert_eq!(SystemTime::from_unix_seconds(i64::MAX).unix_seconds(), max);
        assert_eq!(SystemTime::from_unix_parts(i64::MIN, 5).unix_seconds(), -max);
    }

    /// From one end of a word to the other is past the longest Duration:
    /// the longest one, either way round.
    #[test]
    fn between_the_ends_is_the_longest_duration() {
        let (lo, hi) = (at(Word::MIN, 0), at(Word::MAX, 0));
        assert_eq!(hi.duration_since(lo).unwrap(), Duration::MAX);
        assert_eq!(lo.duration_since(hi).unwrap_err().duration(), Duration::MAX);
        let d = at(Word::new(3), 100).duration_since(at(Word::new(1), 200));
        assert_eq!(parts(d.unwrap()), (1, 999_999_900));
    }

    /// From a moment before the epoch to Word::MAX seconds, a span that
    /// overflows a word of seconds only before the nanosecond borrow: the
    /// Duration fits, and is exact, not the longest one.
    #[test]
    fn between_borrows_before_it_clamps() {
        let (a, b) = (at(Word::new(-1), 500), at(Word::MAX, 0));
        let max = Word::MAX.to_i64();
        assert_eq!(parts(b.duration_since(a).unwrap()), (max, 999_999_500));
    }

    /// A damaged inode's time (fsck's BadNanos) still makes a SystemTime
    /// whose nanoseconds are 0 to 999,999,999, as the struct promises.
    #[test]
    fn a_stat_time_past_a_second_of_nanoseconds_carries() {
        let t = SystemTime::from_unix_parts_w(Word::ZERO, Word::new(1_500_000_000));
        assert_eq!(since_epoch(t), (1, 500_000_000));
        let t = SystemTime::from_unix_parts_w(Word::ZERO, Word::new(-1));
        assert_eq!(since_epoch(t), (-1, 999_999_999));
    }
}
