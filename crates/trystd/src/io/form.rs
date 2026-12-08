//! Format values: the form a piece is written in, as typed values rather
//! than format strings (#221). Each is a `Piece` of its own, so a field
//! holds any piece and fields nest:
//!
//! ```ignore
//! line.emit(Pad0(minutes, 2));        // {:02}
//! line.emit(Right(size, 8));          // {:>8}
//! line.emit(Left(name, 16));          // {:<16}
//! line.emit(Pad0(Oct(mode), 3));      // {:03o}
//! line.emit(Hept(word));              // balanced base 27
//! ```
//!
//! Widths count bytes, as `Line::str_left` always has, so they differ
//! from a format string's, which counts characters, only for text that
//! is not ASCII. A field cut off at the end of the line pads by what of
//! its piece was kept (`written`). The binary radices take binary values
//! only (`Hex` and `Oct` of a `B32`), and the ternary ones words, so a
//! value is never spelled in a radix foreign to it.

use trynum::{B32, Trit, Tryte, Word};

use super::{Line, Piece};
use crate::time::Duration;

/// A piece that is a number, whose first byte may be its `-` sign: the
/// pieces `Pad0` may pad. `Tern` is not one, since its `-` is a digit.
pub trait Number: Piece {}

impl Number for usize {}
impl Number for Word {}
impl Number for Tryte {}
impl Number for Trit {}
impl Number for B32 {}
impl Number for Hex {}
impl Number for Oct {}
impl Number for Hept {}

/// The number, with zeros after its sign to fill `width` columns:
/// `{:0width}`.
#[derive(Clone, Copy)]
pub struct Pad0<P>(pub P, pub usize);

/// The piece, with spaces before it to fill `width` columns:
/// `{:>width}`.
#[derive(Clone, Copy)]
pub struct Right<P>(pub P, pub usize);

/// The piece, with spaces after it to fill `width` columns:
/// `{:<width}`.
#[derive(Clone, Copy)]
pub struct Left<P>(pub P, pub usize);

/// One raw byte, written as it is: `Octet(b'\n')`. The owner's rule
/// (#221): a `u8` is no piece, so a raw octet is always spelled out.
#[derive(Clone, Copy)]
pub struct Octet(pub u8);

/// A word in balanced ternary, `+0-` (`Word::write_tern`).
#[derive(Clone, Copy)]
pub struct Tern(pub Word);

/// A word in balanced base 27, in trynum's alphabet
/// (`Word::HEPT_DIGITS`, `Word::write_hept`).
#[derive(Clone, Copy)]
pub struct Hept(pub Word);

/// A binary value in hexadecimal, lower case: `{:x}`.
#[derive(Clone, Copy)]
pub struct Hex(pub B32);

/// A binary value in octal: `{:o}`.
#[derive(Clone, Copy)]
pub struct Oct(pub B32);

/// A duration in milliseconds, to the microsecond: 12.345. From 4,000
/// seconds on, whole milliseconds.
#[derive(Clone, Copy)]
pub struct Millis(pub Duration);

/// Where `piece` started and how many of its bytes the line kept. A
/// field pads by what was kept, so one cut off at the end of the line
/// pads as if its piece were that short: `Right(1234, 5)` with three
/// bytes left keeps `  1`, not the ` 12` of the whole field. No program
/// fills a line, and counting the dropped bytes too cost every program
/// that writes a line some 150 trytes (#221).
#[inline]
fn written<P: Piece>(piece: &P, line: &mut Line) -> (usize, usize) {
    let start = line.len;
    piece.emit_to(line);
    (start, line.len - start)
}

impl<P: Number> Piece for Pad0<P> {
    fn emit_to(&self, line: &mut Line) {
        let (start, n) = written(&self.0, line);
        if n < self.1 {
            let signed = line.as_bytes().get(start) == Some(&b'-');
            line.insert(start + usize::from(signed), b'0', self.1 - n);
        }
    }
}

impl<P: Piece> Piece for Right<P> {
    fn emit_to(&self, line: &mut Line) {
        let (start, n) = written(&self.0, line);
        if n < self.1 {
            line.insert(start, b' ', self.1 - n);
        }
    }
}

impl<P: Piece> Piece for Left<P> {
    fn emit_to(&self, line: &mut Line) {
        let (_, n) = written(&self.0, line);
        if n < self.1 {
            line.insert(line.len, b' ', self.1 - n);
        }
    }
}

impl Piece for Octet {
    #[inline]
    fn emit_to(&self, line: &mut Line) {
        line.bytes(&[self.0]);
    }
}

impl Piece for Tern {
    #[inline]
    fn emit_to(&self, line: &mut Line) {
        self.0.write_tern(&mut |digits: &[u8]| {
            line.bytes(digits);
        });
    }
}

impl Piece for Hept {
    #[inline]
    fn emit_to(&self, line: &mut Line) {
        self.0.write_hept(&mut |digits: &[u8]| {
            line.bytes(digits);
        });
    }
}

const HEX_DIGITS: &[u8; 16] = b"0123456789abcdef";

impl Piece for Hex {
    fn emit_to(&self, line: &mut Line) {
        let mut buf = [0u8; 8];
        for (i, o) in self.0.to_be_bytes().into_iter().enumerate() {
            buf[2 * i] = HEX_DIGITS[usize::from(o >> 4)];
            buf[2 * i + 1] = HEX_DIGITS[usize::from(o & 15)];
        }
        let first = buf.iter().position(|&d| d != b'0').unwrap_or(buf.len() - 1);
        line.bytes(&buf[first..]);
    }
}

impl Piece for Oct {
    fn emit_to(&self, line: &mut Line) {
        let eight = Word::new(8);
        let mut buf = [0u8; 11]; // a B32's 32 bits, three a digit
        let mut at = buf.len();
        let mut v = word_of(self.0);
        loop {
            at -= 1;
            buf[at] = b'0' + (v % eight).to_u8().unwrap_or(0); // always 0 to 7
            v = v / eight;
            if v == Word::ZERO {
                break;
            }
        }
        line.bytes(&buf[at..]);
    }
}

impl Piece for Millis {
    #[inline]
    fn emit_to(&self, line: &mut Line) {
        line.write_millis(self.0);
    }
}

/// A binary value as the word of the same value, for its decimal and
/// octal digits: 2^32 is far inside a word's range.
pub(super) fn word_of(b: B32) -> Word {
    let byte = Word::new(256);
    b.to_be_bytes().into_iter().fold(Word::ZERO, |w, o| w * byte + Word::from(o))
}
