// A member's header, a record in POSIX's ustar format: where each field
// is, and the numbers and the name in them.

pub const RECORD: Word = 512;

// Where a field starts, and its size.
#[derive(Copy, Clone)]
pub struct Field { at: Word, width: Word }

static NAME: Field = Field { at: 0, width: 100 };
pub static MODE: Field = Field { at: 100, width: 8 };
pub static UID: Field = Field { at: 108, width: 8 };
pub static GID: Field = Field { at: 116, width: 8 };
pub static SIZE: Field = Field { at: 124, width: 12 };
pub static MTIME: Field = Field { at: 136, width: 12 };
pub static CHKSUM: Field = Field { at: 148, width: 8 };
const TYPEFLAG: Word = 156;
const MAGIC: Word = 257; // "ustar\0" and version "00"
static PREFIX: Field = Field { at: 345, width: 155 };

pub const REGULAR: Tryte = '0';
pub const DIRECTORY: Tryte = '5';

// The first tryte of a number in base 256, as GNU tar and star write one
// that does not fit its octal field.
const BASE_256: Tryte = 128;

pub struct Header { pub record: [Tryte; RECORD] }

impl Header {
    pub fn new() -> Header { Header { record: [0; RECORD] } }

    pub fn is_empty(self) -> bool { self.record[..].all(fn(t) t == 0) }

    pub fn kind(self) -> Tryte { self.record[TYPEFLAG] }

    // Put `n`, 0 or more, in field `f`: in octal, a 0 after it, or if it is
    // too big for that in base 256, the mark and then the number, its
    // first digit first.
    pub fn put(inout self, f: Field, n: Word) {
        let end = f.at + f.width;
        self.record[end - 1] = 0;
        if self.digits(f.at, end - 1, n, 8, '0') != 0 {
            self.digits(f.at + 1, end, n, 256, 0);
            self.record[f.at] = BASE_256;
        }
    }

    // Fill `at` to `end` with the last digits of `n`, each added to `nought`:
    // what is left of `n`.
    fn digits(inout self, at: Word, end: Word, n: Word, base: Word, nought: Tryte) -> Word {
        let mut rest = n;
        for i in at..end {
            self.record[at + end - 1 - i] = nought + (rest % base) as Tryte;
            rest /= base;
        }
        rest
    }

    // The number in field `f`, in octal up to a space or a 0, or in base 256
    // after the mark: None for another character, or one past a word.
    pub fn get(self, f: Field) -> Option[Word] {
        let field = self.record[f.at..f.at + f.width];
        let mut n: Word = 0;
        if field[0] == BASE_256 {
            for t in field[1..] {
                if t < 0 || t > 255 {
                    return None;
                }
                n = n.checked_mul(256)?.checked_add(t as Word)?;
            }
            return Some(n);
        }
        for t in field[field.position(fn(t) t != ' ').unwrap_or(f.width)..] {
            if t == ' ' || t == 0 {
                break;
            }
            if t < '0' || t > '7' {
                return None;
            }
            n = n * 8 + (t - '0') as Word; // twelve digits at most
        }
        Some(n)
    }

    // What the checksum is to be: the sum of the trytes as bytes, its own
    // field counted as spaces. Trytes that are no bytes, in a name, could take it
    // out of what its six digits hold, so it is kept in them.
    pub fn sum(self) -> Word {
        let mut sum = CHKSUM.width * ' ' as Word;
        for i in 0..RECORD {
            if i < CHKSUM.at || i >= CHKSUM.at + CHKSUM.width {
                sum += self.record[i] as Word;
            }
        }
        sum.abs() % 262144
    }

    // Say what kind of member it is, and end the header: the magic, and the
    // checksum of all the rest.
    pub fn finish(inout self, kind: Tryte) {
        self.record[TYPEFLAG] = kind;
        self.text(MAGIC, "ustar\000");
        let sum = self.sum();
        // Six digits, a 0, then a space.
        self.put(Field { at: CHKSUM.at, width: CHKSUM.width - 1 }, sum);
        self.record[CHKSUM.at + CHKSUM.width - 1] = ' ';
    }

    fn text(inout self, at: Word, s: [Tryte]) {
        for i in 0..s.len() {
            self.record[at + i] = s[i];
        }
    }

    // Put `name` in: whole in the name field, or split at a / into prefix
    // and name. False if it cannot fit.
    pub fn set_name(inout self, name: [Tryte]) -> bool {
        if name.len() <= NAME.width {
            self.text(NAME.at, name);
            return true;
        }
        // The first / that leaves at most 100 after it and 155 before.
        for i in name.len() - NAME.width - 1..name.len().min(PREFIX.width + 1) {
            if name[i] == '/' {
                self.text(PREFIX.at, name[..i]);
                self.text(NAME.at, name[i + 1..]);
                return true;
            }
        }
        false
    }

    // The member's name, prefix and name joined.
    pub fn name(self) -> Vec[Tryte] {
        let mut name = Vec::of(self.until_0(PREFIX));
        if !name.is_empty() {
            name.push('/');
        }
        name.append(self.until_0(NAME));
        name
    }

    fn until_0(self, f: Field) -> [Tryte] from self {
        let end = f.at + self.record[f.at..f.at + f.width].position(fn(t) t == 0).unwrap_or(f.width);
        self.record[f.at..end]
    }
}
