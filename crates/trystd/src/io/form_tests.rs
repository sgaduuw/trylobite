//! The typed writer (#221): each piece and format value writes what the
//! format string it replaces writes, pinned in `line_tests`, and the
//! macros write what the plain `emit` chain writes.

extern crate std;

use super::form::{Hept, Hex, Left, Millis, Oct, Octet, Pad0, Right, Tern};
use super::line_tests::{NUMS, WIDTHS, padded_zeros};
use super::*;
use crate::time::Duration;
use alloc::format;
use alloc::string::String;
use alloc::vec::Vec;
use trynum::{B32, Float, Trit, Tryte, Word};

fn text(l: &Line) -> String {
    String::from(core::str::from_utf8(l.as_bytes()).unwrap())
}

fn emitted<P: Piece>(p: P) -> String {
    text(Line::new().emit(p))
}

/// The NUMS that fit a word, as words.
fn words() -> impl Iterator<Item = (i64, Word)> {
    NUMS.into_iter().filter_map(|n| Word::from_i64(n).map(|w| (n, w)))
}

const BINARY: [u32; 8] = [0, 1, 8, 10, 0o644, 0o100_755, 0x8000_0000, u32::MAX];

#[test]
fn plain_pieces() {
    assert_eq!(emitted("abc"), "abc");
    assert_eq!(emitted(&b"de"[..]), "de");
    assert_eq!(emitted(b"fg"), "fg");
    assert_eq!(emitted(Octet(b'h')), "h");
    assert_eq!(emitted(Octet(0)), "\0");
    assert_eq!(emitted(Tryte::MIN), "-9841");
    assert_eq!(emitted(Tryte::MAX), "9841");
    assert_eq!(emitted(Trit::NEG), "-1");
    assert_eq!(emitted(Trit::ZERO), "0");
    assert_eq!(emitted(Trit::POS), "1");
}

#[test]
fn a_word_is_decimal_as_format_writes() {
    for (n, w) in words() {
        assert_eq!(emitted(w), format!("{n}"));
    }
}

#[test]
fn a_float_is_its_shortest_decimal() {
    let w = |n: i64| Float::from_word(Word::new(n));
    // 0.5 is E = -1's largest float, 0.49999999997...; 0.5 reads back.
    assert_eq!(emitted(Float::ONE / w(2)), "0.5");
    assert_eq!(emitted(-(w(27) / w(10))), "-2.7");
    assert_eq!(emitted(w(10) * w(10) * w(10)), "1000");
    assert_eq!(emitted(Float::NAN), "NaN");
    assert_eq!(emitted(Float::NEG_INFINITY), "-inf");
    assert_eq!(emitted(Right(w(2).sqrt(), 14)), "  1.4142135624");
}

#[test]
fn binary_values_in_decimal_hex_and_octal() {
    for v in BINARY {
        let b = B32::from_u32(v);
        assert_eq!(emitted(b), format!("{v}"));
        assert_eq!(emitted(Hex(b)), format!("{v:x}"));
        assert_eq!(emitted(Oct(b)), format!("{v:o}"));
        assert_eq!(emitted(Pad0(Oct(b), 3)), format!("{v:03o}"));
        assert_eq!(emitted(Pad0(Hex(b), 2)), format!("{v:02x}"));
    }
}

#[test]
fn zero_padding_is_formats() {
    for (n, w, want) in padded_zeros() {
        assert_eq!(emitted(Pad0(Word::new(n), w)), want);
    }
    for (n, word) in words() {
        for w in WIDTHS {
            assert_eq!(emitted(Pad0(word, w)), format!("{n:0w$}"), "{n} in {w}");
        }
    }
}

#[test]
fn right_and_left_are_formats() {
    for (n, word) in words() {
        for w in WIDTHS {
            assert_eq!(emitted(Right(word, w)), format!("{n:>w$}"));
            assert_eq!(emitted(Left(word, w)), format!("{n:<w$}"));
        }
    }
    for s in ["", "ab", "sshd", "a-name-of-17-chr"] {
        for w in [0, 5, 16] {
            assert_eq!(emitted(Right(s, w)), format!("{s:>w$}"));
            assert_eq!(emitted(Left(s, w)), format!("{s:<w$}"));
        }
    }
}

#[test]
fn fields_nest() {
    for (n, word) in words() {
        let inner = format!("{n:03}");
        assert_eq!(emitted(Right(Pad0(word, 3), 8)), format!("{inner:>8}"));
        assert_eq!(emitted(Left(Pad0(word, 3), 8)), format!("{inner:<8}"));
    }
    assert_eq!(emitted(Right(Hept(Word::new(14)), 4)), "  1M");
    assert_eq!(emitted(Pad0(Hept(Word::new(-14)), 4)), "00ZD");
}

#[test]
fn tern_and_hept_are_trynums_spellings() {
    for (_, w) in words() {
        let mut tern = Vec::new();
        w.write_tern(&mut |b: &[u8]| tern.extend_from_slice(b));
        let mut hept = Vec::new();
        w.write_hept(&mut |b: &[u8]| hept.extend_from_slice(b));
        assert_eq!(Line::new().emit(Tern(w)).as_bytes(), &tern[..]);
        assert_eq!(Line::new().emit(Hept(w)).as_bytes(), &hept[..]);
    }
    assert_eq!(emitted(Hept(Word::MAX)), "DDDDDDDDD");
    assert_eq!(emitted(Tern(Word::new(-14))), "-+++");
}

#[test]
fn millis_is_lines() {
    for d in [Duration::from_micros(Word::new(12_345)), Duration::new(Word::new(4_000), Word::new(500_999_999))] {
        assert_eq!(emitted(Millis(d)), text(Line::new().millis(d)));
    }
}

/// A field cut off at the end of the line pads by what of its piece the
/// line kept; what runs past `LINE_MAX` is dropped, never a panic.
#[test]
fn a_field_at_the_end_of_the_line_pads_by_what_was_kept() {
    let fill = [b'x'; LINE_MAX - 3];
    // Three bytes left: "123" of 1234 is kept, so the field pads as for a
    // three-digit piece. The whole field, " 1234", would have kept " 12";
    // the difference is accepted rather than count dropped bytes (form.rs,
    // `written`).
    let mut l = Line::new();
    l.bytes(&fill).emit(Right(Word::new(1234), 5));
    assert_eq!(&l.as_bytes()[LINE_MAX - 3..], b"  1");
    let mut l = Line::new();
    l.bytes(&fill).emit(Pad0(Word::new(-7), 4)).emit("z");
    assert_eq!(&l.as_bytes()[LINE_MAX - 3..], b"-00");
    let mut l = Line::new();
    l.bytes(&fill).emit(Right(Pad0(Word::new(5), 3), 6));
    assert_eq!(&l.as_bytes()[LINE_MAX - 3..], b"   ");
    // Wholly past the end: nothing is written, nothing is disturbed.
    let mut l = Line::new();
    l.bytes(&[b'y'; LINE_MAX]).emit(Right(Word::new(5), 3)).emit(Pad0(Word::new(-5), 9));
    assert_eq!(l.as_bytes(), &[b'y'; LINE_MAX][..]);
}

#[test]
fn say_writes_what_the_emit_chain_writes() {
    let (w, b) = (Word::new(-42), B32::from_u32(0o755));
    let mut said = Line::new();
    crate::say!(said; "pid ", w, Octet(b' '), Pad0(Oct(b), 4), Right("x", 3));
    let mut chained = Line::new();
    chained.emit("pid ").emit(w).emit(Octet(b' ')).emit(Pad0(Oct(b), 4)).emit(Right("x", 3));
    assert_eq!(said.as_bytes(), chained.as_bytes());
    assert_eq!(text(&said), "pid -42 0755  x");
    // A trailing comma is allowed.
    let mut l = Line::new();
    crate::say!(l; "a", "b",);
    assert_eq!(l.as_bytes(), b"ab");
}

/// A width past the end of the line, even one a caller's subtraction
/// wrapped, is padding dropped past `LINE_MAX` (ruling 1), not a panic.
#[test]
fn a_width_past_the_line_is_dropped_not_a_panic() {
    for width in [LINE_MAX + 1, usize::MAX - 1, usize::MAX] {
        let mut l = Line::new();
        l.emit("abc").emit(Right("b", width)).emit("c");
        assert_eq!(l.as_bytes().len(), LINE_MAX);
        assert_eq!(&l.as_bytes()[..4], b"abc ");
        let mut l = Line::new();
        l.emit("abc").emit(Left("b", width)).emit(Pad0(Word::new(-1), width));
        assert_eq!(&l.as_bytes()[..5], b"abcb ");
    }
}

/// A usize is a number in decimal, and a raw byte is an `Octet`: a `u8`
/// itself is no piece (the owner's rule, #221).
#[test]
fn a_usize_is_decimal_and_a_byte_an_octet() {
    assert_eq!(emitted(0usize), "0");
    assert_eq!(emitted(u32::MAX as usize), "4294967295");
    let mut l = Line::new();
    crate::say!(l; "count ", 65usize);
    assert_eq!(text(&l), "count 65");
    assert_eq!(emitted(Octet(65)), "A");
    // A bare literal is a usize: its number, never a raw byte.
    assert_eq!(text(Line::new().emit(5)), "5");
    let mut l = Line::new();
    crate::say!(l; "n=", 65, " of ", 300);
    assert_eq!(text(&l), "n=65 of 300");
    assert_eq!(emitted(usize::from(65u8)), "65");
    // A length takes zeros as any number does.
    assert_eq!(emitted(Pad0(7usize, 3)), "007");
    assert_eq!(emitted(Right(Pad0(42usize, 4), 6)), "  0042");
}

#[test]
fn an_error_writes_what_line_error_writes() {
    for e in [Error::from_raw_w(sys::word::E_NOENT), Error::new(ErrorKind::Other, "custom why")] {
        assert_eq!(emitted(&e), text(Line::new().error(&e)));
        let mut said = Line::new();
        crate::say!(said; "wc: ", "a.txt", ": ", &e);
        let mut chained = Line::new();
        chained.str("wc: a.txt: ").error(&e);
        assert_eq!(said.as_bytes(), chained.as_bytes());
    }
}

/// On a 64-bit host a usize can run past a word, which detrytus's 32-bit
/// one never does: a debug build stops rather than print 0.
#[test]
#[cfg(debug_assertions)]
#[should_panic(expected = "usize past a word")]
fn a_usize_past_a_word_is_caught_in_debug() {
    let _ = emitted(usize::MAX);
}
