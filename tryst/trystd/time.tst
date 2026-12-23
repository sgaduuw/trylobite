// The calendar: Utc of crates/trystd/src/time.rs, to the minute.

// A moment in UTC, in the proleptic Gregorian calendar, as Unix time
// counts it: every day 86,400 seconds.
#[derive(Copy, Clone)]
pub struct Utc {
    pub year: Word,
    pub month: Word,
    pub day: Word,
    pub hour: Word,
    pub minute: Word,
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
        Utc {
            year: yoe + era * 400 + (if month <= 2 { 1 } else { 0 }),
            month: month,
            day: doy - (153 * mp + 2) / 5 + 1,
            hour: rest / 3600,
            minute: rest / 60 % 60,
        }
    }
}
