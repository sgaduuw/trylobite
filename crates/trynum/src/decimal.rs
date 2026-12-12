//! A float in decimal, as Rust's `{}` writes an `f64`: the fewest
//! significant digits that read back as the same float, the nearest of
//! those, positional with no exponent.
//!
//! The digits come from Burger and Dybvig's free-format algorithm
//! ("Printing Floating-Point Numbers Quickly and Accurately", 1996): a
//! positive float `v` stands for every real that rounds to it, an
//! interval from half way down to the float below to half way up to the
//! one above. Digits of `v` are made one at a time, and the first place
//! at which a number of that many digits lies inside the interval ends
//! them. With ties toward zero (isa.md 7.11) the low end, toward zero,
//! rounds to the float below and is outside; the high end rounds to `v`
//! and is inside. The interval is lopsided at the bottom of an
//! exponent's range, where the floats below are three times closer, and
//! at the top, where the next float up has the next exponent.
//!
//! Everything is exact, so the numbers are big: a float spans about
//! 10^±173 and subnormals go to 10^−183. [`Big`] is a natural number of
//! 16-bit limbs, enough for the largest value the digits need, about
//! 10^186.

use core::cmp::Ordering;

use crate::Word;

/// Limbs of 16 bits: 704 bits, past 10^211.
const LIMBS: usize = 44;
const LIMB: u32 = 1 << 16;

/// The smallest and largest normal significands, (3^20 + 1)/2 and
/// (3^21 − 1)/2, and the place of a subnormal's last trit. Significands
/// are Words, each operation one instruction on detrytus, where an i64
/// multiplication or division is a helper call; places are i32.
const M_NORMAL: Word = Word::new(1_743_392_201);
const M_MAX: Word = Word::new(5_230_176_601);
const Q_MIN: i32 = -383;

/// A natural number, least significant limb first, `len` of them in use.
#[derive(Clone, Copy)]
struct Big {
    limb: [u32; LIMBS],
    len: usize,
}

impl Big {
    /// `n`, at least 0.
    fn of(n: Word) -> Big {
        let limb = Word::new(i64::from(LIMB));
        let mut b = Big { limb: [0; LIMBS], len: 0 };
        let mut n = n;
        while n > Word::ZERO {
            b.limb[b.len] = (n % limb).to_u32().unwrap_or(0); // under 2^16
            n = n / limb;
            b.len += 1;
        }
        b
    }

    /// `self × x`, `x` at most 2^16.
    fn mul(&mut self, x: u32) {
        let mut carry = 0;
        for l in &mut self.limb[..self.len] {
            let p = *l * x + carry;
            *l = p % LIMB;
            carry = p / LIMB;
        }
        while carry > 0 {
            self.limb[self.len] = carry % LIMB;
            carry /= LIMB;
            self.len += 1;
        }
    }

    /// `self × base^n`, in steps of `base^per`, which is at most 2^16.
    fn mul_pow(&mut self, base: u32, per: i32, n: i32) {
        let mut n = n;
        let step = base.pow(per.unsigned_abs());
        while n >= per {
            self.mul(step);
            n -= per;
        }
        while n > 0 {
            self.mul(base);
            n -= 1;
        }
    }

    fn mul3(&mut self, n: i32) {
        self.mul_pow(3, 9, n);
    }

    fn mul10(&mut self, n: i32) {
        self.mul_pow(10, 4, n);
    }

    fn add(&mut self, o: &Big) {
        let mut carry = 0;
        let n = self.len.max(o.len);
        for i in 0..n {
            let s = self.limb[i] + o.limb[i] + carry;
            self.limb[i] = s % LIMB;
            carry = s / LIMB;
        }
        self.len = n;
        if carry > 0 {
            self.limb[n] = carry;
            self.len = n + 1;
        }
    }

    /// `self − o`, which must be at least 0.
    fn sub(&mut self, o: &Big) {
        let mut borrow = 0;
        for i in 0..self.len {
            let take = o.limb[i] + borrow;
            if self.limb[i] >= take {
                self.limb[i] -= take;
                borrow = 0;
            } else {
                self.limb[i] = self.limb[i] + LIMB - take;
                borrow = 1;
            }
        }
        while self.len > 0 && self.limb[self.len - 1] == 0 {
            self.len -= 1;
        }
    }

    fn cmp(&self, o: &Big) -> Ordering {
        if self.len != o.len {
            return self.len.cmp(&o.len);
        }
        for i in (0..self.len).rev() {
            if self.limb[i] != o.limb[i] {
                return self.limb[i].cmp(&o.limb[i]);
            }
        }
        Ordering::Equal
    }

    /// Whether `self + o ≥ s`.
    fn plus_reaches(&self, o: &Big, s: &Big) -> bool {
        let mut sum = *self;
        sum.add(o);
        sum.cmp(s) != Ordering::Less
    }
}

/// The digits of a positive float `m · 3^q` (its significand and the
/// place of its last trit) and where they go: the value is `0.d₁d₂… ×
/// 10^k`. At most 12 digits (a float has under 10.1).
pub(crate) struct Digits {
    pub(crate) digit: [u8; 12],
    pub(crate) n: usize,
    pub(crate) k: i32,
}

/// The shortest digits of `m · 3^q`, `m` > 0 a float's significand, `q`
/// its place (`E − 20`, or −383 for a subnormal).
pub(crate) fn shortest(m: Word, q: i32) -> Digits {
    // A word no operation makes may hold a normal value unnormalised.
    let (mut m, mut q) = (m, q);
    while m < M_NORMAL && q > Q_MIN {
        m = m * Word::new(3);
        q -= 1;
    }
    // In units of u = 3^(q−1)/2: v is 6m, the low end 2 or 3 below it
    // (2 at the bottom of an exponent's range, where the float below,
    // M_MAX at q − 1, is 2/3 of a place down), the high end 3 above (6
    // at M_MAX, where the float above, M_NORMAL at q + 1, is 2 places up).
    let below = Word::new(if m == M_NORMAL && q > Q_MIN { 2 } else { 3 });
    let above = Word::new(if m == M_MAX { 6 } else { 3 });
    let e = q - 1;
    // A first guess at k, where 10^k just passes the high end: log10 of
    // m · 3^q is about q · 0.47712 + 9.5. The loops below correct it.
    let mut k = (q * 47_712 + 950_000).div_euclid(100_000) + 1;
    // v / 10^k = r / s, and the ends' distances are lo / s and hi / s.
    let (mut r, mut lo, mut hi) = (Big::of(Word::new(6) * m), Big::of(below), Big::of(above));
    let mut s = Big::of(Word::new(2));
    for x in [&mut r, &mut lo, &mut hi] {
        x.mul3(e.max(0));
        x.mul10((-k).max(0));
    }
    s.mul3((-e).max(0));
    s.mul10(k.max(0));
    // The high end below 10^k (it is inside, so equal is too far)...
    while r.plus_reaches(&hi, &s) {
        s.mul(10);
        k += 1;
    }
    // ...and at least 10^(k − 1), so the first digit is not 0.
    loop {
        let mut ten = r;
        ten.add(&hi);
        ten.mul(10);
        if ten.cmp(&s) != Ordering::Less {
            break;
        }
        for x in [&mut r, &mut lo, &mut hi] {
            x.mul(10);
        }
        k -= 1;
    }
    let mut out = Digits { digit: [0; 12], n: 0, k };
    loop {
        for x in [&mut r, &mut lo, &mut hi] {
            x.mul(10);
        }
        let mut d = 0u8;
        while r.cmp(&s) != Ordering::Less {
            r.sub(&s);
            d += 1;
        }
        // The digits so far are above the low end (outside), or with
        // one more on the last they are at most the high end (inside).
        let low_ok = r.cmp(&lo) == Ordering::Less;
        let high_ok = r.plus_reaches(&hi, &s);
        if low_ok || high_ok {
            let mut twice = r;
            twice.add(&r);
            // Both: the nearer, and on a tie the one toward zero.
            let up = high_ok && (!low_ok || twice.cmp(&s) == Ordering::Greater);
            out.digit[out.n] = d + u8::from(up);
            out.n += 1;
            return out;
        }
        out.digit[out.n] = d;
        out.n += 1;
    }
}

/// The longest decimal: a subnormal's "0." and 182 zeros before its
/// digits, a sign, and room.
const LONGEST: usize = 200;

/// Write `-` if `negative`, then the digits positionally.
pub(crate) fn write<W: FnMut(&[u8])>(negative: bool, d: &Digits, out: &mut W) {
    let mut buf = [b'0'; LONGEST];
    let mut at = 0;
    if negative {
        buf[at] = b'-';
        at += 1;
    }
    let n = d.n as i32;
    if d.k <= 0 {
        // 0.000ddd: the zeros are already in the buffer.
        buf[at + 1] = b'.';
        at += 2 + d.k.unsigned_abs() as usize;
    }
    for (i, &digit) in d.digit[..d.n].iter().enumerate() {
        if d.k > 0 && i as i32 == d.k {
            buf[at] = b'.';
            at += 1;
        }
        buf[at] = b'0' + digit;
        at += 1;
    }
    if d.k > n {
        at += (d.k - n) as usize; // whole: the zeros are there already
    }
    out(&buf[..at]);
}

/// A word's exponent and significand: `E = x[26:21]`, `M = x[20:0]`.
pub(crate) fn fields(x: Word) -> (i32, Word) {
    // Dropping the low 21 balanced trits leaves E; what they were is M.
    let e = x.shr_trits(21);
    (e.to_i32().unwrap_or(0), x - e.shl_trits(21)) // E is within ±364
}
