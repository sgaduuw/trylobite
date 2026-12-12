//! The ternary float instructions (detrytus isa.md 7.11) on the host,
//! for `sys`: each gives the word the instruction gives, rounding to
//! nearest, so that host tests check what the machine will do.
//!
//! A float is `E = x[26:21]`, `M = x[20:0]`, worth `M · 3^(E − 20)`
//! (E = −364: `M · 3^−383`, subnormal; E = +364: an infinity when
//! |M| = 3^20, else a NaN). Each operation works out its exact result as
//! `(s + f) · 3^e`: an integer `s`, and a fraction `f` of a unit, at
//! most a half, of which only the sign matters. [`round`] takes that to
//! the nearest float once, ties toward zero.

/// 3^21, the weight of the exponent field.
const E_UNIT: i64 = 10_460_353_203;
/// The largest significand, (3^21 − 1)/2.
const M_MAX: i128 = 5_230_176_601;
/// The smallest normalised significand, (3^20 + 1)/2.
const M_NORMAL: i128 = 1_743_392_201;
/// 3^20: an infinity's significand.
const INF_M: i64 = 3_486_784_401;
const E_MAX: i64 = 363;
/// The special exponent, ±364.
const E_SPECIAL: i64 = 364;
/// The place of a subnormal's last trit, and E = −363's.
const Q_MIN: i64 = -E_MAX - 20;
/// The largest word, (3^27 − 1)/2.
const WORD_MAX: i64 = 3_812_798_742_493;

pub(crate) const NAN: i64 = E_SPECIAL * E_UNIT;
pub(crate) const INF: i64 = NAN + INF_M;
pub(crate) const NEG_INF: i64 = NAN - INF_M;

/// A float word, taken apart.
#[derive(Clone, Copy, PartialEq, Eq)]
enum F {
    Nan,
    /// The sign of an infinity.
    Inf(i64),
    /// Worth `m · 3^q`.
    Fin(i128, i64),
}

fn unpack(x: i64) -> F {
    let e = (x + (E_UNIT - 1) / 2).div_euclid(E_UNIT);
    let m = x - e * E_UNIT;
    match e {
        E_SPECIAL if m.abs() == INF_M => F::Inf(m.signum()),
        E_SPECIAL => F::Nan,
        _ if e == -E_SPECIAL => F::Fin(i128::from(m), Q_MIN),
        _ => F::Fin(i128::from(m), e - 20),
    }
}

fn pow3(n: i64) -> i128 {
    3i128.pow(u32::try_from(n).unwrap_or(0))
}

/// How many balanced trits `x` needs: 0 for zero.
fn trits(x: i128) -> i64 {
    let (mut n, mut half) = (0, 0i128);
    while x.abs() > half {
        n += 1;
        half = half * 3 + 1;
    }
    n
}

/// The word for `m · 3^q`, `m` within 21 trits and normalised at `q`,
/// or `q` = [`Q_MIN`]. Past the largest finite float is an infinity.
fn pack(m: i128, q: i64) -> i64 {
    if m == 0 {
        return 0;
    }
    if q + 20 > E_MAX {
        return if m > 0 { INF } else { NEG_INF };
    }
    let e = if m.abs() < M_NORMAL {
        -E_SPECIAL
    } else {
        q + 20
    };
    let m = i64::try_from(m).unwrap_or(0); // within 21 trits
    e * E_UNIT + m
}

/// An exact result, `(s + f) · 3^e`: `rest` is the sign of `f`, which
/// is under half a unit, or exactly half on the side away from zero (a
/// quotient's tie, which `s`'s truncation then rounds toward zero).
#[derive(Clone, Copy)]
struct Exact {
    s: i128,
    e: i64,
    rest: i128,
}

const fn exact(s: i128, e: i64) -> Exact {
    Exact { s, e, rest: 0 }
}

/// The nearest float to an exact result, ties toward zero.
fn round(x: Exact) -> i64 {
    let Exact { s, e, rest } = x;
    if s == 0 {
        // Nothing has a fraction of a unit without a unit above it.
        return 0;
    }
    let q = (e + trits(s) - 21).max(Q_MIN);
    let cut = q - e;
    if cut <= 0 {
        return pack(s * pow3(-cut), q);
    }
    if cut >= trits(s) {
        // Under half of the smallest subnormal (or exactly half, a tie).
        return 0;
    }
    // Truncating balanced trits is rounding to nearest: t is the
    // nearest place on q's grid, r + f what is left, at most half. Only
    // a quotient can tie, and its half lies away from zero (`fdiv`), so
    // t is then the place toward zero, as ties go.
    let unit = pow3(cut);
    let r = (s + (unit - 1) / 2).rem_euclid(unit) - (unit - 1) / 2;
    let t = (s - r) / unit;
    let below = if r != 0 { r.signum() } else { rest };
    // Just above the bottom of q's range the floats below are three
    // times closer, and their largest, M_MAX at q − 1, is two thirds of
    // a place under t: nearer from a third of a place down, and on a
    // tie, being nearer zero, chosen.
    let third = unit / 3;
    if t.abs() == M_NORMAL && q > Q_MIN && below == -t.signum() {
        let at_least_third = r.abs() > third || (r.abs() == third && rest != t.signum());
        if at_least_third {
            return pack(t.signum() * M_MAX, q - 1);
        }
    }
    pack(t, q)
}

/// `a · 3^ea + b · 3^eb`: exact when the two overlap enough to fit an
/// i128, else the larger to 51 trits and the smaller as what it adds
/// to those, and the sign of what lies below them.
fn sum(a: i128, ea: i64, b: i128, eb: i64) -> Exact {
    if a == 0 {
        return exact(b, eb);
    }
    if b == 0 {
        return exact(a, ea);
    }
    let (ta, tb) = (ea + trits(a), eb + trits(b));
    let low = ea.min(eb);
    if ta.max(tb) - low <= 78 {
        return exact(a * pow3(ea - low) + b * pow3(eb - low), low);
    }
    let ((big, ebig, tbig), (small, esmall, tsmall)) = if ta >= tb {
        ((a, ea, ta), (b, eb, tb))
    } else {
        ((b, eb, tb), (a, ea, ta))
    };
    // At least 29 trits below the 21 any result keeps (its top is at
    // most one under the larger's), so the rest only decides the side.
    let e = tbig - 51;
    let s = big * pow3(ebig - e);
    if tsmall <= e {
        // All of it below e, and under half a unit of e.
        return Exact {
            s,
            e,
            rest: small.signum(),
        };
    }
    let cut = e - esmall;
    let unit = pow3(cut);
    let r = (small + (unit - 1) / 2).rem_euclid(unit) - (unit - 1) / 2;
    Exact {
        s: s + (small - r) / unit,
        e,
        rest: r.signum(),
    }
}

fn inf(sign: i64) -> i64 {
    if sign > 0 { INF } else { NEG_INF }
}

pub(crate) fn fadd(a: i64, b: i64) -> i64 {
    match (unpack(a), unpack(b)) {
        (F::Nan, _) | (_, F::Nan) => NAN,
        (F::Inf(x), F::Inf(y)) if x != y => NAN,
        (F::Inf(_), _) => a,
        (_, F::Inf(_)) => b,
        (F::Fin(ma, qa), F::Fin(mb, qb)) => round(sum(ma, qa, mb, qb)),
    }
}

/// Negation: the significand negated, the exponent kept.
fn negate(x: i64) -> i64 {
    let e = (x + (E_UNIT - 1) / 2).div_euclid(E_UNIT);
    e * E_UNIT - (x - e * E_UNIT)
}

pub(crate) fn fsub(a: i64, b: i64) -> i64 {
    if unpack(b) == F::Nan {
        return NAN;
    }
    fadd(a, negate(b))
}

/// The sign of a product of an infinity and something.
fn sign(f: F) -> i64 {
    match f {
        F::Inf(x) => x,
        F::Fin(m, _) => i64::try_from(m.signum()).unwrap_or(0),
        F::Nan => 0,
    }
}

pub(crate) fn fmul(a: i64, b: i64) -> i64 {
    match (unpack(a), unpack(b)) {
        (F::Nan, _) | (_, F::Nan) => NAN,
        (F::Fin(ma, qa), F::Fin(mb, qb)) => round(exact(ma * mb, qa + qb)),
        (x, y) => match sign(x) * sign(y) {
            0 => NAN, // an infinity times zero
            s => inf(s),
        },
    }
}

pub(crate) fn fma(a: i64, b: i64, c: i64) -> i64 {
    let (fa, fb, fc) = (unpack(a), unpack(b), unpack(c));
    if fa == F::Nan || fb == F::Nan || fc == F::Nan {
        return NAN;
    }
    match (fa, fb, fc) {
        (F::Fin(ma, qa), F::Fin(mb, qb), F::Fin(mc, qc)) => round(sum(ma * mb, qa + qb, mc, qc)),
        (F::Fin(..), F::Fin(..), _) => c,
        _ => match sign(fa) * sign(fb) {
            0 => NAN,
            s if matches!(fc, F::Inf(y) if y != s) => NAN,
            s => inf(s),
        },
    }
}

pub(crate) fn fdiv(a: i64, b: i64) -> i64 {
    match (unpack(a), unpack(b)) {
        (F::Nan, _) | (_, F::Nan) | (F::Inf(_), F::Inf(_)) => NAN,
        (F::Inf(x), y) => inf(if sign(y) == 0 { x } else { x * sign(y) }),
        (F::Fin(..), F::Inf(_)) => 0,
        (F::Fin(0, _), F::Fin(0, _)) => NAN,
        (x @ F::Fin(..), F::Fin(0, _)) => inf(sign(x)),
        (F::Fin(ma, qa), F::Fin(mb, qb)) => {
            // A quotient of at least 26 trits, to the nearest integer,
            // what is left over saying which side. On a tie (2|rem| =
            // |mb|) the quotient stays truncated, toward zero, and the
            // half is on its far side.
            let p = 26 + trits(mb) - trits(ma);
            let n = ma * pow3(p);
            let mut quot = n / mb;
            let mut rem = n - quot * mb;
            if 2 * rem.abs() > mb.abs() {
                quot += rem.signum() * mb.signum();
                rem = n - quot * mb;
            }
            round(Exact {
                s: quot,
                e: qa - qb - p,
                rest: rem.signum() * mb.signum(),
            })
        }
    }
}

/// ⌊√x⌋ for x ≥ 0, by Newton's method from above.
fn isqrt(x: i128) -> i128 {
    if x < 2 {
        return x;
    }
    let mut r = x;
    let mut next = (r + 1) / 2;
    while next < r {
        r = next;
        next = (r + x / r) / 2;
    }
    r
}

pub(crate) fn fsqrt(a: i64) -> i64 {
    match unpack(a) {
        F::Nan | F::Inf(-1) => NAN,
        F::Inf(_) => a,
        F::Fin(0, _) => 0,
        F::Fin(m, _) if m < 0 => NAN,
        F::Fin(m, q) => {
            // √(m · 3^p) · 3^((q − p)/2), q − p even, with about 54 trits
            // under the root, so the root has 27.
            let mut p = 54 - trits(m);
            if (q - p).rem_euclid(2) != 0 {
                p += 1;
            }
            let x = m * pow3(p);
            let mut r = isqrt(x);
            // Past r + ½ when x > r² + r + ¼, that is x − r² > r.
            if x - r * r > r {
                r += 1;
            }
            // Never exactly half way: (2r + 1)²/4 is not a whole number.
            round(Exact {
                s: r,
                e: (q - p) / 2,
                rest: (x - r * r).signum(),
            })
        }
    }
}

/// The order of two values that are not NaNs: −1, 0 or +1.
fn order(a: F, b: F) -> i64 {
    match (a, b) {
        (F::Inf(x), F::Inf(y)) => (x - y).signum(),
        (F::Inf(x), _) => x,
        (_, F::Inf(y)) => -y,
        (F::Fin(ma, qa), F::Fin(mb, qb)) => {
            let narrow = |v: i128| i64::try_from(v.signum()).unwrap_or(0);
            if ma.signum() != mb.signum() {
                return narrow(ma.signum() - mb.signum());
            }
            let low = qa.min(qb);
            let (ta, tb) = (qa + trits(ma), qb + trits(mb));
            if ta.max(tb) - low > 78 {
                // So far apart that the top trits decide.
                return (ta - tb).signum() * narrow(ma);
            }
            narrow(ma * pow3(qa - low) - mb * pow3(qb - low))
        }
        _ => 0,
    }
}

pub(crate) fn fmin(a: i64, b: i64) -> i64 {
    pick(a, b, -1)
}

pub(crate) fn fmax(a: i64, b: i64) -> i64 {
    pick(a, b, 1)
}

/// `b` when it is ordered `want` of `a` (or `a` is a NaN), else `a`.
fn pick(a: i64, b: i64, want: i64) -> i64 {
    match (unpack(a), unpack(b)) {
        (F::Nan, F::Nan) => NAN,
        (F::Nan, _) => b,
        (_, F::Nan) => a,
        (x, y) => {
            if order(y, x) == want {
                b
            } else {
                a
            }
        }
    }
}

/// The significand of a word.
fn significand(x: i64) -> i64 {
    let e = (x + (E_UNIT - 1) / 2).div_euclid(E_UNIT);
    x - e * E_UNIT
}

pub(crate) fn fcmp(a: i64, b: i64) -> i32 {
    // NaNs with a negative significand below −∞, the others above +∞.
    let rank = |x: i64| -> i64 {
        match unpack(x) {
            F::Nan if significand(x) < 0 => -1,
            F::Nan => 1,
            _ => 0,
        }
    };
    let (ra, rb) = (rank(a), rank(b));
    let o = if ra != rb {
        (ra - rb).signum()
    } else if ra != 0 {
        (significand(a) - significand(b)).signum()
    } else {
        order(unpack(a), unpack(b))
    };
    i32::try_from(o).unwrap_or(0)
}

fn relation(a: i64, b: i64, holds: fn(i64) -> bool) -> i32 {
    let (x, y) = (unpack(a), unpack(b));
    if x == F::Nan || y == F::Nan {
        0
    } else if holds(order(x, y)) {
        1
    } else {
        -1
    }
}

pub(crate) fn feq(a: i64, b: i64) -> i32 {
    relation(a, b, |o| o == 0)
}

pub(crate) fn flt(a: i64, b: i64) -> i32 {
    relation(a, b, |o| o < 0)
}

pub(crate) fn fle(a: i64, b: i64) -> i32 {
    relation(a, b, |o| o <= 0)
}

pub(crate) fn fclass(a: i64) -> i32 {
    match unpack(a) {
        F::Nan => 1,
        F::Inf(x) => 4 * i32::try_from(x).unwrap_or(0),
        F::Fin(0, _) => 0,
        F::Fin(m, q) => {
            let s = i32::try_from(m.signum()).unwrap_or(0);
            // Normal when its top trit, q + trits − 1, is at −363 or above.
            if q + trits(m) > -E_MAX { 3 * s } else { 2 * s }
        }
    }
}

/// `fcvt.f.i`: a word as a float.
pub(crate) fn fcvt_f_i(n: i64) -> i64 {
    round(exact(i128::from(n), 0))
}

/// `fcvt.i.f` (nearest) or `fcvt.i.f.rtz` (toward zero): saturating at
/// a word's bounds, NaN 0.
fn to_int(a: i64, toward_zero: bool) -> i64 {
    let (m, q) = match unpack(a) {
        F::Nan => return 0,
        F::Inf(x) => return x * WORD_MAX,
        F::Fin(m, q) => (m, q),
    };
    let n = if q >= 0 {
        if trits(m) + q > 28 {
            return i64::try_from(m.signum()).unwrap_or(0) * WORD_MAX;
        }
        m * pow3(q)
    } else if -q > trits(m) {
        0 // under half: nearest and toward zero agree
    } else {
        let unit = pow3(-q);
        if toward_zero {
            m / unit
        } else {
            // Balanced truncation is nearest; a fraction of a float is a
            // finite ternary expansion, so never a half.
            let r = (m + (unit - 1) / 2).rem_euclid(unit) - (unit - 1) / 2;
            (m - r) / unit
        }
    };
    let n = n.clamp(-i128::from(WORD_MAX), i128::from(WORD_MAX));
    i64::try_from(n).unwrap_or(0)
}

pub(crate) fn fcvt_i_f(a: i64) -> i64 {
    to_int(a, false)
}

pub(crate) fn fcvt_i_f_rtz(a: i64) -> i64 {
    to_int(a, true)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn trits_counts_balanced_digits() {
        assert_eq!(trits(0), 0);
        assert_eq!(trits(1), 1);
        assert_eq!(trits(-1), 1);
        assert_eq!(trits(2), 2);
        assert_eq!(trits(4), 2);
        assert_eq!(trits(5), 3);
        assert_eq!(trits(M_MAX), 21);
        assert_eq!(trits(M_NORMAL), 21);
        assert_eq!(trits(M_NORMAL - 1), 20);
    }

    #[test]
    fn isqrt_floors() {
        for x in 0..2000i128 {
            let r = isqrt(x);
            assert!(r * r <= x && (r + 1) * (r + 1) > x, "{x}");
        }
        let big = 3i128.pow(55);
        let r = isqrt(big);
        assert!(r * r <= big && (r + 1) * (r + 1) > big);
    }
}
