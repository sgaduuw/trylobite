// The clocks, and the calendar: SystemTime and Utc of
// crates/trystd/src/time.rs, as much as the programs need.

use layout::E_INVAL;
use layout::SYS_CLOCK;
use layout::SYS_MONOTONIC;
use layout::SYS_SLEEP;
use layout::SYS_STEPCLOCK;
use os;
use sys::halves;
use sys::tst_sys;
use sys::tst_sys2;

// The time of day, in seconds since 1970 began.
pub fn now() -> Word {
    // SAFETY: the call takes nothing, and cannot fail.
    unsafe { tst_sys(SYS_CLOCK, 0, 0, 0, 0, 0) }
}

// The same, and the microseconds past that second.
pub fn now_parts() -> (Word, Word) {
    let mut more: [Word; 3] = [0; 3];
    // SAFETY: the call takes nothing, and the rest of its answer goes to
    // all words of more, which is this call's alone.
    let secs = unsafe { tst_sys2(SYS_CLOCK, 0, 0, 0, builtin::addr_mut(more[0]) as Word) };
    (secs, more[0])
}

// The same in microseconds.
pub fn now_micros() -> DWord {
    let (secs, micros) = now_parts();
    secs as DWord * 1000000 + micros as DWord
}

// Move the time of day by `micros` microseconds, back if below 0: a word
// of them is only 44 days, and a clock not yet set is off by decades.
// E_PERM but for a program /etc/init names.
pub fn step(micros: DWord) -> Result[(), Word] {
    let secs = (micros / 1000000) as Word;
    if secs as DWord != micros / 1000000 {
        return Err(E_INVAL);
    }
    // SAFETY: the call names no memory. / and % round toward 0, so both are
    // of one sign, as it takes them.
    let got = unsafe { tst_sys(SYS_STEPCLOCK, secs, (micros % 1000000) as Word, 0, 0, 0) };
    if got < 0 { Err(got) } else { Ok(()) }
}

// How long the machine has run, in seconds.
pub fn uptime() -> Word {
    // SAFETY: the call takes nothing, and cannot fail.
    unsafe { tst_sys(SYS_MONOTONIC, 0, 0, 0, 0, 0) }
}

// The same in nanoseconds.
pub fn uptime_nanos() -> DWord {
    let mut more: [Word; 3] = [0; 3];
    // SAFETY: the call takes nothing, and the rest of its answer goes to
    // all words of more, which is this call's alone.
    let secs = unsafe { tst_sys2(SYS_MONOTONIC, 0, 0, 0, builtin::addr_mut(more[0]) as Word) };
    secs as DWord * 1000000000 + more[0] as DWord
}

// The machine's clock, in ticks since boot.
pub fn ticks() -> DWord { os::info().time() }

// Wait until that clock reaches `until`.
pub fn sleep_until(until: DWord) {
    let (low, high) = halves(until);
    // SAFETY: the call names no memory.
    unsafe { tst_sys(SYS_SLEEP, low, high, 0, 0, 0) };
}

// Wait `nanos` nanoseconds of real time, by the monotonic clock.
pub fn sleep_nanos(nanos: DWord) {
    let until = uptime_nanos() + nanos;
    loop {
        let left = until - uptime_nanos();
        if left <= 0 {
            return;
        }
        // A tick is about a microsecond: an hour of them at most before
        // the clock is read again, so that what they are off by stays small.
        sleep_until(ticks() + (left / 1000).max(1).min(3600000000));
    }
}

// A moment in UTC, in the proleptic Gregorian calendar, as Unix time
// counts it: every day 86,400 seconds.
#[derive(Copy, Clone)]
pub struct Utc {
    pub year: Word,
    pub month: Word,
    pub day: Word,
    pub hour: Word,
    pub minute: Word,
    pub second: Word,
    pub weekday: Word, // 0, Sunday, to 6
    pub yday: Word, // 1 to 366
}

// `a / b`, rounded down, for a `b` above 0: `/` rounds toward 0, which
// would put the last hours of 1969 in 1970.
fn floor(a: Word, b: Word) -> Word {
    if a % b < 0 { a / b - 1 } else { a / b }
}

impl Utc {
    // The moment `secs` seconds after 1970 began. The date is Howard
    // Hinnant's civil_from_days, which counts in 400-year eras of 146,097
    // days, from March so that a leap day comes last.
    pub fn of(secs: Word) -> Utc {
        let days = floor(secs, 86400);
        let rest = secs - days * 86400;
        let z = days + 719468;
        let era = floor(z, 146097);
        let doe = z - era * 146097; // 0 to 146,096
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365; // 0 to 399
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100); // 0 to 365
        let mp = (5 * doy + 2) / 153; // 0 to 11, March first
        let month = if mp < 10 { mp + 3 } else { mp - 9 };
        // Of the year this March is in.
        let leap = yoe % 4 == 0 && (yoe % 100 != 0 || yoe == 0);
        Utc {
            year: yoe + era * 400 + (if month <= 2 { 1 } else { 0 }),
            month: month,
            day: doy - (153 * mp + 2) / 5 + 1,
            hour: rest / 3600,
            minute: rest / 60 % 60,
            second: rest % 60,
            // 1970 began on a Thursday.
            weekday: days + 4 - floor(days + 4, 7) * 7,
            // From March, day 0 is the 60th of the year, or the 61st.
            yday: if month <= 2 { doy - 305 } else { doy + (if leap { 61 } else { 60 }) },
        }
    }
}
