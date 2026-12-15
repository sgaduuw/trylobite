//! rsay: trystd's typed writer on detrytus (#221). Every piece, format
//! value, `Line` wrapper and macro writes a line, a label first;
//! tests/test_say.py holds each line to what Python's own formatting
//! writes for the same value, so a writer that disagrees on the machine
//! shows up here. The operands go through `opaque`, so rustc cannot work
//! the lines out at build time: the machine writes them.
#![no_std]

use trynum::{B32, DWord, Trit, Tryte, Word};
use trystd::io::form::{Hept, Hex, Left, Millis, Oct, Octet, Pad0, Right, Tern};
use trystd::io::{Error, ErrorKind};
use trystd::net::Ipv4Addr;
use trystd::prelude::*;
use trystd::time::Duration;

trystd::main!(run);

/// `v`, read back through a volatile load, which rustc cannot see past.
fn opaque<T: Copy>(v: T) -> T {
    // SAFETY: a volatile read of a live local through a valid reference.
    unsafe { core::ptr::read_volatile(&v) }
}

const WORDS: [Word; 15] = [
    Word::ZERO,
    Word::ONE,
    Word::new(-1),
    Word::new(13),
    Word::new(-13),
    Word::new(14),
    Word::new(-14),
    Word::new(9_841),
    Word::new(-9_841),
    Word::MAX,
    Word::MIN,
    Word::new(1_234),
    Word::new(-1_234),
    Word::new(123_456_789_012),
    Word::new(-987_654_321),
];

const WIDTHS: [usize; 5] = [0, 2, 5, 13, 30];

fn run() {
    words();
    binary();
    others();
    wrappers();
    macros();
}

fn words() {
    for w in WORDS {
        let w = opaque(w);
        sayln!("dec ", w, " tern ", Tern(w), " hept ", Hept(w));
        for width in WIDTHS {
            let width = opaque(width);
            sayln!("pad0 ", width, " ", Pad0(w, width));
            sayln!("right ", width, " [", Right(w, width), "] [", Left(w, width), "]");
        }
        sayln!("nest [", Right(Pad0(w, 3), 8), "]");
    }
}

fn binary() {
    for v in [0, 8, 0o644, 0o100_755, 0x8000_0000, 0xFFFF_FFFF] {
        let b = opaque(B32::from_u32(v));
        sayln!("b32 ", b, " ", Hex(b), " ", Oct(b), " ", Pad0(Oct(b), 3), " ", Pad0(Hex(b), 2));
    }
}

fn others() {
    sayln!("str ", opaque("abc"), " ", &b"de"[..], " ", b"fg", " ", Octet(opaque(b'h')));
    sayln!("tryte ", opaque(Tryte::MIN), " ", opaque(Tryte::MAX));
    sayln!("trit ", opaque(Trit::NEG), " ", opaque(Trit::ZERO), " ", opaque(Trit::POS));
    // Past a word, to DWord's edges and 25!, bin/rfact's largest (#223).
    for d in [
        DWord::ZERO,
        DWord::new(-1),
        DWord::new(3_812_798_742_494),
        DWord::new(-3_812_798_742_494),
        DWord::new(15_511_210_043_330_985_984_000_000),
        DWord::MAX,
        DWord::MIN,
    ] {
        sayln!("dword ", opaque(d), " [", Right(opaque(d), 30), "]");
    }
    sayln!("rs [", Right(opaque("ab"), 5), "] [", Left(opaque("sshd"), 16), "]");
    let micros = [Word::ZERO, Word::new(999), Word::new(12_345), Word::new(1_000_005)];
    for us in micros {
        sayln!("ms ", Millis(Duration::from_micros(opaque(us))));
    }
    sayln!("ms ", Millis(Duration::new(opaque(Word::new(3_999)), opaque(Word::new(999_999_999)))));
    sayln!("ms ", Millis(Duration::new(opaque(Word::new(4_000)), opaque(Word::new(500_999_999)))));
    // A field cut off at the end of the line pads by what of its piece
    // was kept: "123" of 1234 in three bytes, so two spaces and "1".
    let mut edge = Line::new();
    edge.bytes(&[b'x'; 509]).emit(Right(opaque(Word::new(1_234)), 5));
    sayln!("edge [", &edge.as_bytes()[509..], "]");
}

/// The old `Line` methods: `str`, `byte`, `error` and `millis` now write
/// through `emit`, while `num`, `num_right`, `str_left` and `ip` keep
/// their own bodies until #223. The i64s past a u32 take num's 64-bit
/// path.
fn wrappers() {
    let nums = [
        0,
        -5,
        4_294_967_296,
        3_812_798_742_494,
        -3_812_798_742_494,
        9_223_372_036_854_775_807,
        -9_223_372_036_854_775_808,
    ];
    for n in nums {
        let n = opaque(n);
        let mut l = Line::new();
        l.str("num ").num(n).str(" [").num_right(n, opaque(30)).str("]");
        let _ = l.print();
    }
    let mut l = Line::new();
    l.str("left [").str_left(opaque("ps"), opaque(6)).str("]");
    let _ = l.print();
    let mut l = Line::new();
    l.str("millis ").millis(Duration::from_micros(opaque(Word::new(12_345))));
    let _ = l.print();
    let e = Error::new(ErrorKind::Other, "custom why");
    let mut l = Line::new();
    l.str("error ").error(&opaque(e)).str(" ").ip(opaque(Ipv4Addr::new(10, 0, 2, 255)));
    let _ = l.print();
    sayln!("piece ", &opaque(e), " ", opaque(4_294_967_295usize), " ", opaque(0usize));
}

fn macros() {
    let w = opaque(Word::new(-42));
    let mut l = Line::new();
    say!(l; "line ", w, Octet(b' '), Hept(w));
    let _ = l.print();
    say!("say ", w);
    say!(" more");
    sayln!();
    esay!("esay ", w);
    esayln!(" err");
    sayln!("end");
}
