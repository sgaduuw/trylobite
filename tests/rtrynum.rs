//! rtrynum: trynum's types on detrytus. Each line is a label and what one
//! operation gave, the edges of the types among them; tests/test_trynum.py
//! holds every line to a value it works out in Python by the same rules,
//! so a builtin that disagrees with the host shows up here.
//!
//! The numbers are printed through trynum itself (Word::write_decimal)
//! rather than with print!: the subset counts the print! family (it
//! reaches core::fmt), and this program has no counts. So every word
//! line also holds write_decimal to Python's str on detrytus. `add_words` stays a
//! function of its own so that the test can find a Word addition in the
//! translated assembly (Review Focus 5).
#![no_std]

use core::cmp::Ordering;

use trynum::{B32, B64, DWord, Trit, Tryte, Word};
use trystd::prelude::*;

trystd::main!(run);

/// One line per operation, all written at the end.
struct Out(Vec<u8>);

impl Out {
    fn label(&mut self, label: &str) {
        self.0.extend_from_slice(label.as_bytes());
        self.0.push(b' ');
    }

    fn end(&mut self) {
        self.0.push(b'\n');
    }

    fn word(&mut self, label: &str, w: Word) {
        self.label(label);
        self.decimal(w);
        self.end();
    }

    fn opt(&mut self, label: &str, w: Option<Word>) {
        match w {
            Some(w) => self.word(label, w),
            None => self.text(label, "none"),
        }
    }

    fn text(&mut self, label: &str, text: &str) {
        self.label(label);
        self.0.extend_from_slice(text.as_bytes());
        self.end();
    }

    fn some(&mut self, label: &str, is_some: bool) {
        self.text(label, if is_some { "some" } else { "none" });
    }

    fn order(&mut self, label: &str, o: Ordering) {
        let w = match o {
            Ordering::Less => -Word::ONE,
            Ordering::Equal => Word::ZERO,
            Ordering::Greater => Word::ONE,
        };
        self.word(label, w);
    }

    fn pair(&mut self, label: &str, (lo, hi): (Word, Word)) {
        self.label(label);
        self.decimal(lo);
        self.0.push(b' ');
        self.decimal(hi);
        self.end();
    }

    fn words(&mut self, label: &str, ws: &[Word]) {
        self.label(label);
        for (i, &w) in ws.iter().enumerate() {
            if i > 0 {
                self.0.push(b' ');
            }
            self.decimal(w);
        }
        self.end();
    }

    fn hex(&mut self, label: &str, bytes: &[u8]) {
        const DIGITS: &[u8; 16] = b"0123456789abcdef";
        self.label(label);
        for &b in bytes {
            self.0.push(DIGITS[usize::from(b >> 4)]);
            self.0.push(DIGITS[usize::from(b & 15)]);
        }
        self.end();
    }

    fn decimal(&mut self, w: Word) {
        w.write_decimal(&mut |b: &[u8]| self.0.extend_from_slice(b));
    }

    /// A double word in decimal, digit by digit: the remainder has the
    /// dividend's sign, so each digit is its magnitude, and a negative's
    /// digits come out as they are.
    fn dword(&mut self, label: &str, d: DWord) {
        let ten = DWord::from(Word::new(10));
        self.label(label);
        if d < DWord::ZERO {
            self.0.push(b'-');
        }
        let mut digits = Vec::new();
        let mut v = d;
        loop {
            let r = v % ten;
            let r = if r < DWord::ZERO { -r } else { r };
            let digit = r.to_word().and_then(Word::to_u8);
            digits.push(digit.map_or(b'?', |d| b'0' + d));
            v = v / ten;
            if v == DWord::ZERO {
                break;
            }
        }
        self.0.extend(digits.iter().rev());
        self.end();
    }

    fn dopt(&mut self, label: &str, d: Option<DWord>) {
        match d {
            Some(d) => self.dword(label, d),
            None => self.text(label, "none"),
        }
    }
}

/// A value rustc cannot see through, so the operation on it runs on
/// detrytus rather than being worked out at build time: with trynum's
/// methods inlined, every operation that is not a builtin would
/// otherwise fold on these constant inputs, and the line would report
/// rustc's answer.
fn opaque<T: Copy>(v: T) -> T {
    // SAFETY: a volatile read of a live local through a valid reference.
    unsafe { core::ptr::read_volatile(&v) }
}

/// A Word addition with nothing around it: `+` in a release build is the
/// builtin `add` on detrytus. Kept out of line for the assembly test.
#[inline(never)]
fn add_words(a: Word, b: Word) -> Word {
    a + b
}

/// A chain of Word operations, kept out of line for the assembly test:
/// with trynum's methods inlined, the builtins fuse (detrytus
/// docs/rust.md, "Words and the machine"), one split at the end.
#[inline(never)]
fn chain_words(a: Word, b: Word, c: Word) -> Word {
    (a + b) * c - a
}

// One function per new trynum operation, kept out of line so the
// assembly test can read what each translates to: each must be the
// machine's instructions and no call into trynum or the translator's
// 64-bit helpers (tests/test_trynum.py).
#[inline(never)]
fn neg_word(a: Word) -> Word {
    -a
}

#[inline(never)]
fn abs_word(a: Word) -> Word {
    a.abs()
}

#[inline(never)]
fn rem_euclid_word(a: Word, b: Word) -> Word {
    a.rem_euclid(b)
}

#[inline(never)]
fn b32_of_word(w: Word) -> Option<B32> {
    B32::from_word(w)
}

#[inline(never)]
fn b32_wrapping_of_word(w: Word) -> B32 {
    B32::wrapping_from_word(w)
}

#[inline(never)]
fn word_of_b32(b: B32) -> Word {
    Word::from(b)
}

#[inline(never)]
fn b32_shl_by(b: B32, n: usize) -> B32 {
    b.shl(n)
}

#[inline(never)]
fn b32_shr_by(b: B32, n: usize) -> B32 {
    b.shr(n)
}

#[inline(never)]
fn b64_shl_by(b: B64, n: usize) -> B64 {
    b.shl(n)
}

#[inline(never)]
fn b64_shr_by(b: B64, n: usize) -> B64 {
    b.shr(n)
}

// Through a Word, so that the function is not the identity, which the
// optimizer would drop, calls and all; the value is read opaquely inside
// (the subset keeps `i32` out of this file). `tryte_checked` is the
// control: the same with `Tryte::new`, whose range check is what the
// unchecked form leaves out.
#[inline(never)]
fn tryte_unchecked() -> Word {
    // SAFETY: 9,841 is the largest tryte.
    Word::from(unsafe { Tryte::from_i32_unchecked(opaque(9_841)) })
}

#[inline(never)]
fn tryte_checked() -> Word {
    Word::from(Tryte::new(opaque(9_841)))
}

fn run() -> io::Result<()> {
    let mut o = Out(Vec::new());
    if env::args().nth(1) == Some("div0") {
        // A word divided by zero on the machine: its `div` traps (cause
        // +10), and with SIGFPE at its default the process ends as a
        // fault before it prints.
        o.word(
            "wdiv 5 0",
            opaque(Word::new(5)).wrapping_div(opaque(Word::ZERO)),
        );
        io::stdout().write_all(&o.0)?;
        return Ok(());
    }
    if env::args().nth(1) == Some("shlpast") {
        shl_past_width(&mut o);
        io::stdout().write_all(&o.0)?;
        return Ok(());
    }
    if env::args().nth(1) == Some("rem0") {
        // The same for rem_euclid: its `rem` traps.
        o.word(
            "rem_euclid 5 0",
            opaque(Word::new(5)).rem_euclid(opaque(Word::ZERO)),
        );
        io::stdout().write_all(&o.0)?;
        return Ok(());
    }
    words(&mut o);
    division(&mut o);
    checked(&mut o);
    wide_and_trits(&mut o);
    order(&mut o);
    narrowing(&mut o);
    trytes(&mut o);
    dwords(&mut o);
    binary(&mut o);
    prerequisites(&mut o);
    io::stdout().write_all(&o.0)?;
    Ok(())
}

const BIG: Word = Word::new(123_456_789);
const OTHER: Word = Word::new(-987_654_321);

fn words(o: &mut Out) {
    o.word(
        "add max one",
        add_words(opaque(Word::MAX), opaque(Word::ONE)),
    );
    o.word(
        "add min neg",
        add_words(opaque(Word::MIN), opaque(-Word::ONE)),
    );
    o.word("wadd max one", Word::MAX.wrapping_add(Word::ONE));
    o.word("wsub min one", Word::MIN.wrapping_sub(Word::ONE));
    o.word("sub min one", Word::MIN - Word::ONE);
    o.word("wadd max max", Word::MAX.wrapping_add(Word::MAX));
    o.word("wmul max max", Word::MAX.wrapping_mul(Word::MAX));
    o.word("mul big other", BIG * OTHER);
    o.word("neg min", -Word::MIN);
    o.word(
        "wrapping_new max+1",
        Word::wrapping_new(opaque(3_812_798_742_494)),
    );
    o.opt("from_i64 max+1", Word::from_i64(opaque(3_812_798_742_494)));
    o.opt("from_i64 min", Word::from_i64(opaque(-3_812_798_742_493)));
    o.word(
        "chain big other 3",
        chain_words(opaque(BIG), opaque(OTHER), opaque(Word::new(3))),
    );
    o.word(
        "chain max one max",
        chain_words(opaque(Word::MAX), opaque(Word::ONE), opaque(Word::MAX)),
    );
}

fn division(o: &mut Out) {
    o.word("div -7 2", Word::new(-7) / Word::new(2));
    o.word("rem -7 2", Word::new(-7) % Word::new(2));
    o.word("div 7 -2", Word::new(7) / Word::new(-2));
    o.word("rem 7 -2", Word::new(7) % Word::new(-2));
    o.word("div -7 -2", Word::new(-7) / Word::new(-2));
    o.word("rem -7 -2", Word::new(-7) % Word::new(-2));
    o.word("div min -1", Word::MIN / Word::new(-1));
    o.word("rem min -1", Word::MIN % Word::new(-1));
    o.word("div max 1000", Word::MAX / Word::new(1000));
    o.word("rem min 1000", Word::MIN % Word::new(1000));
    o.word("div other big", OTHER / BIG);
    o.word("rem other big", OTHER % BIG);
}

fn checked(o: &mut Out) {
    o.opt("cadd max one", Word::MAX.checked_add(Word::ONE));
    o.opt("cadd min neg", Word::MIN.checked_add(Word::new(-1)));
    o.opt("cadd max neg", Word::MAX.checked_add(Word::new(-1)));
    o.opt("csub min one", Word::MIN.checked_sub(Word::ONE));
    o.opt("csub max neg", Word::MAX.checked_sub(Word::new(-1)));
    o.opt("csub min neg", Word::MIN.checked_sub(Word::new(-1)));
    o.opt("cmul max 2", Word::MAX.checked_mul(Word::new(2)));
    o.opt(
        "cmul 1e6 3e6",
        Word::new(1_000_000).checked_mul(Word::new(3_000_000)),
    );
    o.opt("cmul min -1", Word::MIN.checked_mul(Word::new(-1)));
    o.opt("cdiv 7 0", Word::new(7).checked_div(Word::ZERO));
    o.opt("cdiv -7 2", Word::new(-7).checked_div(Word::new(2)));
}

fn wide_and_trits(o: &mut Out) {
    o.pair("wide max max", Word::MAX.mul_wide(Word::MAX));
    o.pair("wide max min", Word::MAX.mul_wide(Word::MIN));
    o.pair("wide min min", Word::MIN.mul_wide(Word::MIN));
    o.pair("wide -5 7", Word::new(-5).mul_wide(Word::new(7)));
    o.pair("wide big other", BIG.mul_wide(OTHER));
    o.word("tmin max min", Word::MAX.tmin(Word::MIN));
    o.word("tmax max min", Word::MAX.tmax(Word::MIN));
    o.word("tmin 5 -7", Word::new(5).tmin(Word::new(-7)));
    o.word("tmax 5 -7", Word::new(5).tmax(Word::new(-7)));
    o.word("tmin big other", BIG.tmin(OTHER));
    o.word("tmax big other", BIG.tmax(OTHER));
    o.word("tmin 0 other", Word::ZERO.tmin(OTHER));
    o.word("shl 1 26", Word::ONE.shl_trits(26));
    o.word("shl 1 27", Word::ONE.shl_trits(27));
    o.word("shl max 1", Word::MAX.shl_trits(1));
    o.word("shl -5 3", Word::new(-5).shl_trits(3));
    o.word("shl big 100", BIG.shl_trits(100));
    o.word("shr 5 1", Word::new(5).shr_trits(1));
    o.word("shr 4 1", Word::new(4).shr_trits(1));
    o.word("shr -4 1", Word::new(-4).shr_trits(1));
    o.word("shr max 26", Word::MAX.shr_trits(26));
    o.word("shr min 26", Word::MIN.shr_trits(26));
    o.word("shr max 27", Word::MAX.shr_trits(27));
    o.word("shr other 7", OTHER.shr_trits(7));
}

fn order(o: &mut Out) {
    o.order("cmp -5 3", Word::new(-5).cmp(&Word::new(3)));
    o.order("cmp 3 -5", Word::new(3).cmp(&Word::new(-5)));
    o.order("cmp -2 -1", Word::new(-2).cmp(&Word::new(-1)));
    o.order("cmp -1 -1", Word::new(-1).cmp(&Word::new(-1)));
    o.order("cmp min max", Word::MIN.cmp(&Word::MAX));
    o.text(
        "lt -1 0",
        if Word::new(-1) < Word::ZERO { "1" } else { "0" },
    );
    o.word("max -5 -3", Word::new(-5).max(Word::new(-3)));
    o.word("min -5 -3", Word::new(-5).min(Word::new(-3)));
    // core's sort, which reads Ord's answers: wcmp's -1 among them.
    let mut ws = [
        Word::new(3),
        Word::MIN,
        Word::new(0),
        Word::new(-1),
        Word::MAX,
        Word::new(-2),
        BIG,
        OTHER,
    ];
    ws.sort_unstable();
    o.words("sorted", &ws);
}

fn narrowing(o: &mut Out) {
    // A u32 shown through usize and back into a Word, all checked.
    let u32_word = |w: Word| {
        w.to_u32()
            .and_then(|v| usize::try_from(v).ok())
            .and_then(Word::from_usize)
    };
    let w = |v| opaque(Word::new(v));
    let usize_word = |w: Word| w.to_usize().and_then(Word::from_usize);
    o.opt("to_u32 2^40", u32_word(w(1 << 40)));
    o.opt("to_u32 4e9", u32_word(w(4_000_000_000)));
    o.opt("to_u32 -1", u32_word(w(-1)));
    o.opt("to_usize -1", usize_word(w(-1)));
    o.opt("to_usize 2^32", usize_word(w(1 << 32)));
    o.opt("to_usize 2^32-1", usize_word(w((1 << 32) - 1)));
    o.opt("to_u8 256", w(256).to_u8().map(Word::from));
    o.opt("to_u8 -1", w(-1).to_u8().map(Word::from));
    o.opt("to_u8 255", w(255).to_u8().map(Word::from));
    o.some("to_i32 2^40", w(1 << 40).to_i32().is_some());
    o.some("to_i32 -2^31", w(-(1 << 31)).to_i32().is_some());
    o.some("to_i32 -2^31-1", w(-(1 << 31) - 1).to_i32().is_some());
    o.some("to_i32 2^31-1", w((1 << 31) - 1).to_i32().is_some());
    o.some("to_i32 2^31", w(1 << 31).to_i32().is_some());
    // The value too, the literal's type inferred, not named.
    let same = w(-(1 << 31)).to_i32() == Some(-2_147_483_648);
    o.text("to_i32 -2^31 value", if same { "same" } else { "differs" });
    o.opt("from_usize max", Word::from_usize(opaque(usize::MAX)));
    o.word("from u8 200", Word::from(opaque(200u8)));
    let small = [0, 1, -1, 9, -9, 10, -10].map(|v| opaque(Word::new(v)));
    o.words("decimal", &small);
}

fn trytes(o: &mut Out) {
    let t = |v| opaque(Tryte::new(v));
    let w = |v| opaque(Word::new(v));
    let topt = |t: Option<Tryte>| t.map(Word::from);
    o.word(
        "tryte add max one",
        Word::from(opaque(Tryte::MAX) + Tryte::ONE),
    );
    o.word(
        "tryte sub min one",
        Word::from(opaque(Tryte::MIN) - Tryte::ONE),
    );
    o.word(
        "tryte wadd max max",
        Word::from(opaque(Tryte::MAX).wrapping_add(Tryte::MAX)),
    );
    o.word(
        "tryte wmul max max",
        Word::from(opaque(Tryte::MAX).wrapping_mul(Tryte::MAX)),
    );
    o.word("tryte div -7 2", Word::from(t(-7) / t(2)));
    o.word("tryte rem -7 2", Word::from(t(-7) % t(2)));
    o.opt(
        "tryte cadd max one",
        topt(opaque(Tryte::MAX).checked_add(Tryte::ONE)),
    );
    o.opt(
        "tryte cadd min one",
        topt(opaque(Tryte::MIN).checked_add(Tryte::ONE)),
    );
    o.opt("tryte from word 9842", topt(Tryte::try_from_word(w(9842))));
    o.opt(
        "tryte from word -9841",
        topt(Tryte::try_from_word(w(-9841))),
    );
    o.order("tryte cmp -5 3", t(-5).cmp(&t(3)));
    o.opt("tryte to_u8 -1", t(-1).to_u8().map(Word::from));
    o.opt("tryte to_u8 200", t(200).to_u8().map(Word::from));
    o.word("trit tmin", Word::from(opaque(Trit::NEG).tmin(Trit::POS)));
    o.word("trit tmax", Word::from(opaque(Trit::NEG).tmax(Trit::POS)));
    o.word("trit neg", Word::from(-opaque(Trit::NEG)));
    o.order("trit cmp neg pos", opaque(Trit::NEG).cmp(&Trit::POS));
    o.opt(
        "trit from word 2",
        Trit::try_from_word(w(2)).map(Word::from),
    );
    o.opt(
        "trit from word -1",
        Trit::try_from_word(w(-1)).map(Word::from),
    );
}

fn dwords(o: &mut Out) {
    let wmax = opaque(DWord::from(Word::MAX));
    o.dword("dword add max one", opaque(DWord::MAX) + DWord::ONE);
    o.dword(
        "dword wmul max max",
        opaque(DWord::MAX).wrapping_mul(DWord::MAX),
    );
    o.dopt(
        "dword cadd max one",
        opaque(DWord::MAX).checked_add(DWord::ONE),
    );
    o.dword("dword max word squared", wmax * wmax);
    o.opt("dword to_word w^2", (wmax * wmax).to_word());
    o.opt(
        "dword to_word min",
        opaque(DWord::from(Word::MIN)).to_word(),
    );
    let (a, b) = (
        opaque(DWord::from(Word::new(-7))),
        opaque(DWord::from(Word::new(2))),
    );
    o.dword("dword div -7 2", a / b);
    o.dword("dword rem -7 2", a % b);
}

fn binary(o: &mut Out) {
    let b = |v| opaque(B32::from_u32(v));
    o.hex("b32 wadd", &b(0xFFFF_FFFF).wrapping_add(b(1)).to_be_bytes());
    o.hex(
        "b32 wmul",
        &b(0xDEAD_BEEF).wrapping_mul(b(0x1234_5678)).to_be_bytes(),
    );
    o.hex("b32 wsub", &b(0).wrapping_sub(b(1)).to_be_bytes());
    o.hex("b32 rotl", &b(0x8000_0001).rotate_left(1).to_be_bytes());
    o.hex("b32 shr 32", &b(0xFFFF_FFFF).shr(32).to_be_bytes());
    o.hex("b32 shl 31", &b(1).shl(31).to_be_bytes());
    let bits = (b(0xF0F0_F0F0) & b(0xFF00_FF00)) ^ !b(0x0F0F_0F0F);
    o.hex("b32 bits", &bits.to_be_bytes());
    o.hex("b32 le", &b(0x0102_0304).to_le_bytes());
    o.hex("b32 bit 31", &B32::bit(opaque(31)).to_be_bytes());
    o.hex("b32 bit 32", &B32::bit(opaque(32)).to_be_bytes());
    let ones = Word::from_usize(b(0xF0F0_0001).count_ones());
    o.opt("b32 count", ones);
    let d = |v| opaque(B64::from_u64(v));
    let product = d(0xDEAD_BEEF_CAFE_BABE).wrapping_mul(d(0x0123_4567_89AB_CDEF));
    o.hex("b64 wmul", &product.to_be_bytes());
    o.hex(
        "b64 rotl",
        &d(0x8000_0000_0000_0001).rotate_left(4).to_be_bytes(),
    );
    o.hex(
        "b64 wadd",
        &d(0xFFFF_FFFF_FFFF_FFFF).wrapping_add(d(2)).to_be_bytes(),
    );
}

/// What the fsd and ipd migrations need (#222): abs, rem_euclid, the
/// B32 and Word conversions, shifts by a usize, an unchecked tryte.
fn prerequisites(o: &mut Out) {
    let w = |v| opaque(Word::new(v));
    o.word("abs -5", abs_word(w(-5)));
    o.word("abs 5", abs_word(w(5)));
    o.word("abs min", abs_word(opaque(Word::MIN)));
    o.word("neg big", neg_word(opaque(BIG)));
    o.word("neg max", neg_word(opaque(Word::MAX)));
    o.word("rem_euclid -7 2", rem_euclid_word(w(-7), w(2)));
    o.word("rem_euclid 7 -2", rem_euclid_word(w(7), w(-2)));
    o.word("rem_euclid -7 -2", rem_euclid_word(w(-7), w(-2)));
    o.word("rem_euclid 7 2", rem_euclid_word(w(7), w(2)));
    o.word(
        "rem_euclid min -1",
        rem_euclid_word(opaque(Word::MIN), w(-1)),
    );
    o.word(
        "rem_euclid min 1000",
        rem_euclid_word(opaque(Word::MIN), w(1000)),
    );
    o.word(
        "rem_euclid other big",
        rem_euclid_word(opaque(OTHER), opaque(BIG)),
    );
    o.word(
        "rem_euclid big other",
        rem_euclid_word(opaque(BIG), opaque(OTHER)),
    );
    let from = |v| b32_of_word(w(v)).map(Word::from);
    o.opt("b32 from_word 0", from(0));
    o.opt("b32 from_word 2^32-1", from((1 << 32) - 1));
    o.opt("b32 from_word 2^32", from(1 << 32));
    o.opt("b32 from_word -1", from(-1));
    o.opt("b32 from_word max", from(3_812_798_742_493));
    let wrapped = |v| Word::from(b32_wrapping_of_word(w(v)));
    o.word("b32 wrapping_from_word 2^32", wrapped(1 << 32));
    o.word("b32 wrapping_from_word 2^32+5", wrapped((1 << 32) + 5));
    o.word("b32 wrapping_from_word -1", wrapped(-1));
    o.word("b32 wrapping_from_word -2^32-1", wrapped(-(1 << 32) - 1));
    o.word("b32 wrapping_from_word max", wrapped(3_812_798_742_493));
    o.word("b32 wrapping_from_word min", wrapped(-3_812_798_742_493));
    o.word("b32 to word max", word_of_b32(!opaque(B32::from_u32(0))));
    o.word(
        "b32 to word 2^31",
        word_of_b32(opaque(B32::from_u32(1 << 31))),
    );
    let b = |v| opaque(B32::from_u32(v));
    o.hex("b32 shl by 31", &b32_shl_by(b(1), opaque(31)).to_be_bytes());
    o.hex("b32 shl by 32", &b32_shl_by(b(1), opaque(32)).to_be_bytes());
    o.hex(
        "b32 shr by 31",
        &b32_shr_by(b(0x8000_0000), opaque(31)).to_be_bytes(),
    );
    o.hex(
        "b32 shr by max",
        &b32_shr_by(!b(0), opaque(usize::MAX)).to_be_bytes(),
    );
    // B32 shl past 33 is in `shl_past_width`: it traps until detrytus#151.
    o.hex(
        "b32 shr by 33",
        &b32_shr_by(!b(0), opaque(33)).to_be_bytes(),
    );
    let d = |v| opaque(B64::from_u64(v));
    o.hex("b64 shl by 63", &b64_shl_by(d(1), opaque(63)).to_be_bytes());
    o.hex("b64 shl by 64", &b64_shl_by(d(1), opaque(64)).to_be_bytes());
    o.hex("b64 shl by 65", &b64_shl_by(d(1), opaque(65)).to_be_bytes());
    o.hex(
        "b64 shl by max",
        &b64_shl_by(!d(0), opaque(usize::MAX)).to_be_bytes(),
    );
    o.hex(
        "b64 shr by 63",
        &b64_shr_by(d(1 << 63), opaque(63)).to_be_bytes(),
    );
    o.hex(
        "b64 shr by max",
        &b64_shr_by(!d(0), opaque(usize::MAX)).to_be_bytes(),
    );
    o.word("tryte unchecked max", tryte_unchecked());
    o.word("tryte checked max", tryte_checked());
}

/// A B32 `shl` by a count past the width, read at run time, is 0 and not
/// a trap. The translator emits a `rem` by zero for it (a fault, cause
/// 10) until detrytus#151 is pinned, so these lines run alone, in the
/// `shlpast` mode, where tests/test_trynum.py holds them to a strict
/// xfail that goes red when the pin is bumped and the xfail stays.
fn shl_past_width(o: &mut Out) {
    let b = |v| opaque(B32::from_u32(v));
    o.hex("b32 shl by 33", &b32_shl_by(b(1), opaque(33)).to_be_bytes());
    o.hex(
        "b32 shl by max",
        &b32_shl_by(!b(0), opaque(usize::MAX)).to_be_bytes(),
    );
}
