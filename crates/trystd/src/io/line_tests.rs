//! What `Line` and the format strings it replaces write today, pinned
//! before `Line` grows into the typed writer (#221): every wrapper must
//! go on writing exactly these bytes, and each format value what its
//! format string writes.

extern crate std;

use super::*;
use crate::net::Ipv4Addr;
use crate::time::Duration;
use alloc::format;
use alloc::string::String;

const WORD_MAX: i64 = 3_812_798_742_493;

/// Numbers at the edges: of a digit, a u32 (where `num_right` changes
/// how it divides), a word, and an i64.
pub(super) const NUMS: [i64; 22] = [
    0,
    1,
    -1,
    9,
    -9,
    10,
    -10,
    99,
    -100,
    12_345,
    -12_345,
    4_294_967_295,
    4_294_967_296,
    -4_294_967_296,
    999_999_999_999,
    1_000_000_000_000,
    WORD_MAX,
    -WORD_MAX,
    WORD_MAX + 1,
    -WORD_MAX - 1,
    i64::MAX,
    i64::MIN,
];

pub(super) const WIDTHS: [usize; 8] = [0, 1, 2, 5, 13, 23, 24, 30];

fn text(l: &Line) -> String {
    String::from(core::str::from_utf8(l.as_bytes()).unwrap())
}

#[test]
fn num_writes_what_format_writes() {
    for n in NUMS {
        assert_eq!(text(Line::new().num(n)), format!("{n}"), "{n}");
    }
}

/// Right-aligned as `{:>width}`, but never wider than 24 columns: the
/// digits are put together in a 24-byte buffer.
#[test]
fn num_right_is_right_aligned_up_to_24_columns() {
    for n in NUMS {
        for w in WIDTHS {
            let want = format!("{:>1$}", n, w.min(24));
            assert_eq!(text(Line::new().num_right(n, w)), want, "{n} in {w}");
        }
    }
    assert_eq!(text(Line::new().num_right(5, 30)), format!("{:>24}", 5));
}

/// Left-aligned as `{:<width}`, counting bytes, not characters.
#[test]
fn str_left_pads_by_bytes() {
    for s in ["", "a", "init", "a-much-longer-name"] {
        for w in WIDTHS {
            assert_eq!(text(Line::new().str_left(s, w)), format!("{s:<w$}"));
        }
    }
    assert_eq!(Line::new().str_left("é", 3).as_bytes(), "é ".as_bytes());
}

#[test]
fn millis_to_the_microsecond_below_4000_seconds() {
    let cases = [
        (Duration::ZERO, "0.000"),
        (Duration::from_nanos(Word::new(999)), "0.000"),
        (Duration::from_nanos(Word::new(1_999)), "0.001"),
        (Duration::from_micros(Word::new(999)), "0.999"),
        (Duration::from_micros(Word::new(12_345)), "12.345"),
        (Duration::new(Word::new(1), Word::new(5_000)), "1000.005"),
        (Duration::new(Word::new(3_999), Word::new(999_999_999)), "3999999.999"),
        // From 4,000 seconds on, whole milliseconds and no fraction.
        (Duration::from_secs(Word::new(4_000)), "4000000"),
        (Duration::new(Word::new(4_000), Word::new(500_999_999)), "4000500"),
        // The longest: whole milliseconds past a word, which a product
        // of the seconds would overflow.
        (Duration::MAX, "3812798742493999"),
    ];
    for (d, want) in cases {
        assert_eq!(text(Line::new().millis(d)), want, "{d:?}");
    }
}

#[test]
fn error_writes_its_description() {
    for e in [Error::from_raw(sys::E_NOENT), Error::new(ErrorKind::Other, "custom why")] {
        assert_eq!(Line::new().error(&e).as_bytes(), e.description().as_bytes());
    }
    let e = Error::new(ErrorKind::Other, "custom why");
    assert_eq!(text(Line::new().str("x: ").error(&e)), "x: custom why");
    // The kernel's one code with no name says its number, as Display
    // does (#223); a code no one returns says none.
    assert_eq!(text(Line::new().error(&Error::from_raw(sys::E_AGAIN))), "system error -27");
    assert_eq!(text(Line::new().error(&Error::from_raw(-77))), "system error");
}

#[test]
fn ip_writes_dotted_quads() {
    let a = Ipv4Addr::new(10, 0, 2, 255);
    assert_eq!(text(Line::new().ip(a)), "10.0.2.255");
}

#[test]
fn bytes_str_and_byte_append() {
    let mut l = Line::new();
    l.bytes(b"ab").str("cd").byte(b'e');
    assert_eq!(l.as_bytes(), b"abcde");
}

/// What runs past `LINE_MAX` is dropped, padding included: a field cut
/// off at the end keeps its first bytes, as if written whole.
#[test]
fn what_overflows_the_line_is_dropped() {
    let fill = [b'x'; LINE_MAX - 3];
    let mut l = Line::new();
    l.bytes(&fill).num_right(1234, 5);
    assert_eq!(&l.as_bytes()[LINE_MAX - 3..], b" 12");
    let mut l = Line::new();
    l.bytes(&fill).num_right(-5, 0).str("abc");
    assert_eq!(&l.as_bytes()[LINE_MAX - 3..], b"-5a");
    let mut l = Line::new();
    l.bytes(&fill).str_left("ab", 6).str("z");
    assert_eq!(&l.as_bytes()[LINE_MAX - 3..], b"ab ");
    assert_eq!(l.as_bytes().len(), LINE_MAX);
}

/// `print` and `eprint` end every line, a full one too: the newline
/// takes the last byte rather than being dropped, so what comes next
/// starts a line of its own (#223).
#[test]
fn a_full_line_still_ends_its_line() {
    let mut l = Line::new();
    l.bytes(&[b'x'; LINE_MAX + 10]).end_line();
    assert_eq!(l.as_bytes().len(), LINE_MAX);
    assert_eq!(&l.as_bytes()[LINE_MAX - 2..], b"x\n");
    let mut l = Line::new();
    l.bytes(&[b'x'; LINE_MAX - 1]).end_line();
    assert_eq!(l.as_bytes().len(), LINE_MAX);
    assert_eq!(&l.as_bytes()[LINE_MAX - 2..], b"x\n");
    let mut l = Line::new();
    l.str("ab").end_line();
    assert_eq!(l.as_bytes(), b"ab\n");
}

/// The format strings the new format values replace, at the inputs they
/// are written with across the tree: each format value writes these.
pub(super) fn padded_zeros() -> [(i64, usize, &'static str); 12] {
    [
        (0, 2, "00"),
        (5, 2, "05"),
        (59, 2, "59"),
        (123, 2, "123"),
        (-5, 2, "-5"),
        (-5, 3, "-05"),
        (0, 6, "000000"),
        (1_234, 6, "001234"),
        (-1_234, 6, "-01234"),
        (WORD_MAX, 6, "3812798742493"),
        (-WORD_MAX, 2, "-3812798742493"),
        (7, 0, "7"),
    ]
}

#[test]
fn format_zero_padding_today() {
    for (n, w, want) in padded_zeros() {
        assert_eq!(format!("{n:0w$}"), want);
    }
    assert_eq!(format!("{:02}", 7), "07");
    assert_eq!(format!("{:06}", -7), "-00007");
}

#[test]
fn format_right_and_left_today() {
    assert_eq!(format!("{:>5}", 42), "   42");
    assert_eq!(format!("{:>5}", -42), "  -42");
    assert_eq!(format!("{:>5}", 123_456), "123456");
    assert_eq!(format!("{:>5}", "ab"), "   ab");
    assert_eq!(format!("{:<16}", "sshd"), "sshd            ");
    assert_eq!(format!("{:<16}", "a-name-of-17-chr"), "a-name-of-17-chr");
    assert_eq!(format!("{:<16}", 42), "42              ");
}

#[test]
fn format_octal_and_hex_today() {
    let cases: [(u32, &str, &str); 6] = [
        (0, "000", "0"),
        (8, "010", "8"),
        (0o644, "644", "1a4"),
        (0o7777, "7777", "fff"),
        (0o100_755, "100755", "81ed"),
        (u32::MAX, "37777777777", "ffffffff"),
    ];
    for (v, oct, hex) in cases {
        assert_eq!(format!("{v:03o}"), oct);
        assert_eq!(format!("{v:x}"), hex);
    }
    assert_eq!(format!("{:02x}", 10u32), "0a");
}
