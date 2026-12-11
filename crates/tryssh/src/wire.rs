//! SSH's data types (RFC 4251, section 5): bytes, big-endian uint32s,
//! booleans, strings with their length before them, multiple-precision
//! integers and name-lists, written into a `Vec` and read from a slice.

use alloc::vec::Vec;
use trynum::B32;
use trystd::io;

/// What a message that does not parse is.
pub const MALFORMED: io::Error = io::Error::new(io::ErrorKind::InvalidData, "malformed message");

/// A message being written.
#[derive(Default)]
pub struct Writer(pub Vec<u8>);

impl Writer {
    pub fn new() -> Writer {
        Writer(Vec::new())
    }

    /// A message that starts with its type.
    pub fn msg(kind: u8) -> Writer {
        let mut w = Writer(Vec::with_capacity(64));
        w.byte(kind);
        w
    }

    pub fn byte(&mut self, b: u8) -> &mut Writer {
        self.0.push(b);
        self
    }

    pub fn bool(&mut self, b: bool) -> &mut Writer {
        self.byte(b as u8)
    }

    pub fn u32(&mut self, n: B32) -> &mut Writer {
        self.0.extend_from_slice(&n.to_be_bytes());
        self
    }

    /// A length or count, as a uint32.
    pub fn count(&mut self, n: usize) -> &mut Writer {
        self.u32(b32(n))
    }

    /// Bytes as they are, with no length.
    pub fn raw(&mut self, b: &[u8]) -> &mut Writer {
        self.0.extend_from_slice(b);
        self
    }

    /// A string: its length, then its bytes.
    pub fn string(&mut self, b: &[u8]) -> &mut Writer {
        self.count(b.len()).raw(b)
    }

    /// A non-negative mpint from its big-endian bytes: leading zeros
    /// dropped, and a zero put back in front when the top bit is set, so
    /// that it does not read as negative.
    pub fn mpint(&mut self, be: &[u8]) -> &mut Writer {
        let start = be.iter().position(|&b| b != 0).unwrap_or(be.len());
        let digits = &be[start..];
        let pad = digits.first().is_some_and(|&b| b & 0x80 != 0);
        self.count(digits.len() + pad as usize);
        if pad {
            self.byte(0);
        }
        self.raw(digits)
    }
}

/// A message being read.
pub struct Reader<'a> {
    buf: &'a [u8],
}

impl<'a> Reader<'a> {
    pub fn new(buf: &'a [u8]) -> Reader<'a> {
        Reader { buf }
    }

    fn take(&mut self, n: usize) -> io::Result<&'a [u8]> {
        if n > self.buf.len() {
            return Err(MALFORMED);
        }
        let (head, rest) = self.buf.split_at(n);
        self.buf = rest;
        Ok(head)
    }

    pub fn byte(&mut self) -> io::Result<u8> {
        Ok(self.take(1)?[0])
    }

    pub fn bool(&mut self) -> io::Result<bool> {
        Ok(self.byte()? != 0)
    }

    pub fn u32(&mut self) -> io::Result<B32> {
        let b = self.take(4)?;
        Ok(B32::from_be_bytes([b[0], b[1], b[2], b[3]]))
    }

    pub fn string(&mut self) -> io::Result<&'a [u8]> {
        let n = self.u32()?.to_usize();
        self.take(n)
    }

    /// A string of exactly `N` bytes, such as a key.
    pub fn fixed<const N: usize>(&mut self) -> io::Result<[u8; N]> {
        self.string()?.try_into().map_err(|_| MALFORMED)
    }

    /// What is left.
    pub fn rest(&mut self) -> &'a [u8] {
        core::mem::take(&mut self.buf)
    }
}

/// A length or count as a uint32. Nothing here comes near 4 GiB: a
/// packet is at most MAX_PACKET, and detrytus's `usize` is 32 bits.
pub fn b32(n: usize) -> B32 {
    B32::from_usize(n).unwrap_or_default()
}

/// Whether a comma-separated name-list holds `name`.
pub fn has_name(list: &[u8], name: &[u8]) -> bool {
    list.split(|&b| b == b',').any(|n| n == name)
}
