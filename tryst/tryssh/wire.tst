// SSH's data types (RFC 4251, section 5): octets, big-endian uint32s,
// booleans, strings with their length before them, multiple-precision
// integers and name-lists, written into a Message and read by a Reader.
// An octet is a tryte from 0 to 255.

use fault::Fault;
use octets::field;
use octets::u32::U32;
use trystd::text;
use trystd::text::Span;

// A message being written.
pub struct Message { pub octets: Vec[Tryte] }

impl Message {
    pub fn new() -> Message { Message { octets: Vec::new() } }

    // One that starts with its type.
    pub fn of(kind: Tryte) -> Message {
        let mut m = Message::new();
        m.octet(kind);
        m
    }

    pub fn octet(inout self, t: Tryte) { self.octets.push(t); }

    pub fn flag(inout self, b: bool) { self.octet(if b { 1 } else { 0 }); }

    // `n`, 0 to 2^32 - 1, as a uint32.
    pub fn u32(inout self, n: Word) {
        let mut four: [Tryte; 4] = [0; 4];
        field::put_n(inout four[..], 0, U32::wrap(n), 4);
        self.octets.append(four[..]);
    }

    // Octets as they are, with no length.
    pub fn raw(inout self, s: [Tryte]) { self.octets.append(s); }

    // A string: its length, then its octets.
    pub fn string(inout self, s: [Tryte]) {
        self.u32(s.len());
        self.raw(s);
    }

    // A non-negative mpint from its big-endian octets: leading zeros
    // dropped, and a zero put back in front when the top bit is set, so that
    // it does not read as negative.
    pub fn mpint(inout self, s: [Tryte]) {
        let digits = s[s.position(fn(t) t as Word != 0).unwrap_or(s.len())..];
        let pad = digits.len() > 0 && digits[0] > 127;
        self.u32(digits.len() + if pad { 1 } else { 0 });
        if pad {
            self.octet(0);
        }
        self.raw(digits);
    }
}

// A message being read, from `at` on.
pub struct Reader { octets: [Tryte], at: Word }

impl Reader {
    pub fn new(octets: [Tryte], at: Word) -> Reader from octets {
        Reader { octets: octets, at: at }
    }

    fn take(inout self, n: Word) -> Result[Word, Fault] {
        if n > self.octets.len() - self.at {
            return Err(Fault::malformed());
        }
        self.at += n;
        Ok(self.at - n)
    }

    pub fn flag(inout self) -> Result[bool, Fault] {
        let at = self.take(1)?;
        Ok(self.octets[at] as Word != 0)
    }

    pub fn u32(inout self) -> Result[Word, Fault] {
        let at = self.take(4)?;
        Ok(field::get_n(self.octets, at, 4).word())
    }

    // A string: where it is in what is read.
    pub fn string(inout self) -> Result[Span, Fault] {
        let n = self.u32()?;
        let at = self.take(n)?;
        Ok(Span { start: at, end: at + n })
    }

    // Whether the next is the string `s`.
    pub fn is_string(inout self, s: [Tryte]) -> Result[bool, Fault] {
        let got = self.string()?;
        Ok(got.of(self.octets).same(s))
    }

    // A string of exactly as many octets as `into` has, such as a key.
    pub fn fixed(inout self, inout into: [Tryte]) -> Result[(), Fault] {
        let got = self.string()?;
        if got.end - got.start != into.len() {
            return Err(Fault::malformed());
        }
        for i in into.indices() {
            into[i] = self.octets[got.start + i];
        }
        Ok(())
    }
}

// Whether a comma-separated name-list holds `name`.
pub fn has_name(list: [Tryte], name: [Tryte]) -> bool {
    let mut start = 0;
    loop {
        let end = start + list[start..].position(fn(t) t == ',').unwrap_or(list.len() - start);
        if list[start..end].same(name) {
            return true;
        }
        if end == list.len() {
            return false;
        }
        start = end + 1;
    }
}

// `s` as octets. An octet goes as it is, whatever it stands for, so that
// what one machine sends another gets; a character past 255, as the
// console and a program may give one, is no octet and goes as its UTF-8.
pub fn as_octets(s: [Tryte]) -> Vec[Tryte] {
    let mut out: Vec[Tryte] = Vec::new();
    for t in s {
        if t >= 0 && t < 256 { out.push(t); } else { out.append(text::utf8([t][..])[..]); }
    }
    out
}
