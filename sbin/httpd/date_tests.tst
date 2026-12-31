// Tests of date.tst.

use date;

fn http(secs: Word) -> String {
    let mut out = String::new();
    date::write_http(inout out, secs);
    out
}

fn log(secs: Word) -> String {
    let mut out = String::new();
    date::write_log(inout out, secs);
    out
}

#[test]
fn http_dates() {
    assert(http(784111777)[..].same("Sun, 06 Nov 1994 08:49:37 GMT"));
    assert(http(951782400)[..].same("Tue, 29 Feb 2000 00:00:00 GMT"));
    assert(http(0)[..].same("Thu, 01 Jan 1970 00:00:00 GMT"));
    assert(http(-1)[..].same("Wed, 31 Dec 1969 23:59:59 GMT"));
    assert(http(-62135596800)[..].same("Mon, 01 Jan 0001 00:00:00 GMT"));
    assert(http(253402300799)[..].same("Fri, 31 Dec 9999 23:59:59 GMT"));
    assert(http(253402300800)[..].same("Sat, 01 Jan 10000 00:00:00 GMT"));
}

#[test]
fn log_dates() {
    assert(log(1800000000)[..].same("15/Jan/2027:08:00:00 +0000"));
    assert(log(1709251199)[..].same("29/Feb/2024:23:59:59 +0000"));
    assert(log(1709251200)[..].same("01/Mar/2024:00:00:00 +0000"));
    assert(log(1798761599)[..].same("31/Dec/2026:23:59:59 +0000"));
    assert(log(4107542400)[..].same("01/Mar/2100:00:00:00 +0000"));
    assert(log(-62167219201)[..].same("31/Dec/-001:23:59:59 +0000"));
    assert(log(date::CLOCK_SET)[..].same("01/Jan/2026:00:00:00 +0000"));
}

#[test]
fn the_three_forms_are_read() {
    for_date("Sun, 06 Nov 1994 08:49:37 GMT", 784111777);
    for_date("Sunday, 06-Nov-94 08:49:37 GMT", 784111777);
    for_date("Sun Nov  6 08:49:37 1994", 784111777);
    for_date("Sun, 06 nOV 1994 08:49:37 GMT", 784111777);
    for_date("Wednesday, 31-Dec-69 23:59:59 GMT", 3155759999);
    for_date("Thursday, 01-Jan-70 00:00:00 GMT", 0);
    for_date("Sat, 01 Jan 0000 00:00:00 GMT", -62167219200);
    for_date("Tue, 29 Feb 2000 00:00:00 GMT", 951782400);
}

fn for_date(s: [Tryte], secs: Word) {
    assert_eq(date::parse(s).unwrap(), secs);
}

#[test]
fn others_are_not() {
    assert(date::parse("").is_none());
    assert(date::parse("yesterday").is_none());
    assert(date::parse("Sun, 32 Nov 1994 08:49:37 GMT").is_none());
    assert(date::parse("Sun, 31 Nov 1994 08:49:37 GMT").is_none());
    assert(date::parse("Sun, 00 Nov 1994 08:49:37 GMT").is_none());
    assert(date::parse("Mon, 29 Feb 2100 00:00:00 GMT").is_none());
    assert(date::parse("Sun, 06 Nov 1994 24:00:00 GMT").is_none());
    assert(date::parse("Sun, 06 Nov 1994 08:60:37 GMT").is_none());
    assert(date::parse("Sun, 06 Nov 1994 08:49:60 GMT").is_none());
    assert(date::parse("Sun, 06 Nov 1994 08:49:37 UTC").is_none());
    assert(date::parse("Sun, 06 Nov 1994 08:49:37 GMT x").is_none());
    assert(date::parse("Sun, 06 Nov 1994 08:49:37").is_none());
    assert(date::parse("Sun, 06 Foo 1994 08:49:37 GMT").is_none());
    assert(date::parse("Sun, 6 Nov 1994 08:49:37 GMT").is_none());
    assert(date::parse("Sun, 06 Nov 94 08:49:37 GMT").is_none());
    assert(date::parse("Sun Nov +6 08:49:37 1994").is_none());
    assert(date::parse("Sun Nov 006 08:49:37 1994").is_none());
    assert(date::parse("Sun Nov 99999999999999999999 08:49:37 1994").is_none());
}

#[test]
fn a_date_written_is_read_back() {
    // From the year 0 to 9999, a step that meets every month and hour.
    let mut secs = -62167219200;
    let mut tried = 0;
    while secs < 253402300800 {
        assert_eq(date::parse(http(secs)[..]).unwrap(), secs);
        secs += 86399 * 3701 * 9;
        tried += 1;
    }
    assert_eq(tried, 110);
}
