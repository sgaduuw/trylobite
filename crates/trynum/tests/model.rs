//! trynum against an independent balanced-ternary model.
//!
//! The model works on trit digit lists, as docs/isa.md defines the
//! operations (wrap = keep the low trits, comparison lexicographic on
//! trits, right shift = drop the low trits, tmin/tmax trit by trit), and
//! never calls trynum's own arithmetic. Inputs are the edges plus some
//! thousands of pseudo-random values. Runs in debug and release.

use std::panic::{self, AssertUnwindSafe};

use trynum::{DWord, Tryte, Word};

// trynum's types have Debug only in its own unit tests, so compare
// without printing the values; the message names the case.
macro_rules! chk {
    ($l:expr, $r:expr $(,)?) => { assert!(($l) == ($r)) };
    ($l:expr, $r:expr, $($m:tt)+) => { assert!(($l) == ($r), $($m)+) };
}

const WORD_TRITS: usize = 27;
const DWORD_TRITS: usize = 54;
const TRYTE_TRITS: usize = 9;

fn pow3(n: usize) -> i128 {
    3i128.pow(n as u32)
}

fn half(n: usize) -> i128 {
    (pow3(n) - 1) / 2
}

/// The balanced trits of `v`, lowest first, as many as it takes.
fn trits(mut v: i128) -> Vec<i8> {
    let mut out = Vec::new();
    while v != 0 {
        let d: i8 = match v.rem_euclid(3) {
            0 => 0,
            1 => 1,
            _ => -1,
        };
        out.push(d);
        v = (v - d as i128) / 3;
    }
    out
}

fn value(ts: &[i8]) -> i128 {
    ts.iter().rev().fold(0i128, |acc, &t| acc * 3 + t as i128)
}

/// The low `n` trits of `v`, as a value: the ISA's wrap to n trits.
fn low(v: i128, n: usize) -> i128 {
    let ts = trits(v);
    value(&ts[..ts.len().min(n)])
}

fn padded(v: i128, n: usize) -> Vec<i8> {
    let mut ts = trits(v);
    assert!(ts.len() <= n);
    ts.resize(n, 0);
    ts
}

/// Comparison as the ISA defines it: lexicographic, top trit first.
fn cmp_trits(a: i128, b: i128) -> std::cmp::Ordering {
    let (ta, tb) = (padded(a, WORD_TRITS), padded(b, WORD_TRITS));
    for i in (0..WORD_TRITS).rev() {
        match ta[i].cmp(&tb[i]) {
            std::cmp::Ordering::Equal => {}
            o => return o,
        }
    }
    std::cmp::Ordering::Equal
}

/// `f` on each pair of trits of `a` and `b`, `width` trits each.
fn tritwise(a: i128, b: i128, width: usize, f: fn(i8, i8) -> i8) -> i128 {
    let (ta, tb) = (padded(a, width), padded(b, width));
    let out: Vec<i8> = ta.iter().zip(&tb).map(|(&x, &y)| f(x, y)).collect();
    value(&out)
}

/// Right shift as the ISA defines it: the low n trits of `width`
/// dropped.
fn drop_low(a: i128, n: usize, width: usize) -> i128 {
    let ts = padded(a, width);
    if n >= width { 0 } else { value(&ts[n..]) }
}

/// Left shift: n zero trits below `width` trits, the top n lost.
fn push_low(a: i128, n: usize, width: usize) -> i128 {
    if n >= width {
        return 0;
    }
    let mut ts = vec![0; n];
    ts.extend_from_slice(&padded(a, width)[..width - n]);
    value(&ts)
}

fn trunc_div(a: i128, b: i128) -> (i128, i128) {
    if b == 0 {
        return (0, a);
    }
    let q = (a.abs() / b.abs()) * if (a < 0) != (b < 0) { -1 } else { 1 };
    (q, a - q * b)
}

struct Rng(u128);
impl Rng {
    fn next(&mut self) -> u128 {
        self.0 = self
            .0
            .wrapping_mul(0x2360_ED05_1FC6_5DA4_4385_DF64_9FCC_F645)
            .wrapping_add(0x5851_F42D_4C95_7F2D_1405_7B7E_F767_814F);
        self.0 >> 32
    }
    /// A value in ±max, often at or next to an edge.
    fn pick(&mut self, max: i128) -> i128 {
        let span = 2 * max + 1;
        let r = self.next();
        match r % 8 {
            0 => [max, -max, max - 1, -max + 1, 0, 1, -1, max / 2][(r >> 8) as usize % 8],
            1 => {
                // 3^k plus or minus a little, inside the range.
                let k = (r >> 8) as usize % 30;
                let v =
                    (pow3(k) + (r >> 20) as i128 % 3 - 1) * if r & (1 << 40) != 0 { -1 } else { 1 };
                v.clamp(-max, max)
            }
            2 => ((r >> 8) as i128 % 20_000 - 10_000).clamp(-max, max),
            // A double word's halves at a word's edges, so that carries
            // between them and products past a word come up often.
            3 if max == half(DWORD_TRITS) => {
                let wmax = half(WORD_TRITS);
                let edge = |k: u128| [wmax, -wmax, wmax - 1, -wmax + 1, 0, 1, -1, wmax / 2][k as usize % 8];
                edge(r >> 8) * pow3(WORD_TRITS) + edge(r >> 12)
            }
            _ => ((r >> 4) as i128).rem_euclid(span) - max,
        }
    }
}

fn hush() {
    // Silence trynum's own expected aborts; let the model's failures through.
    panic::set_hook(Box::new(|info| {
        let msg = info
            .payload()
            .downcast_ref::<String>()
            .cloned()
            .or_else(|| info.payload().downcast_ref::<&str>().map(|s| s.to_string()))
            .unwrap_or_default();
        // ... and Rust's own for a wrapping division's zero divisor, and
        // no other: an overflow in the model itself must still be shown.
        let ours = ["Word ", "Tryte ", "DWord "];
        let zero = [
            "attempt to divide by zero",
            "attempt to calculate the remainder with a divisor of zero",
        ];
        if !ours.iter().any(|p| msg.starts_with(p)) && !zero.contains(&msg.as_str()) {
            eprintln!("{info}");
        }
    }));
}

fn quiet<T>(f: impl FnOnce() -> T) -> Option<T> {
    panic::catch_unwind(AssertUnwindSafe(f)).ok()
}

fn w(v: i128) -> Word {
    Word::new(v as i64)
}

fn wi(x: Word) -> i128 {
    x.to_i64() as i128
}

// Cases per type. The review ran 200,000 (about 16 s in a debug build);
// 25,000 keeps `cargo test` near 2 s, and the edge-biased picks still
// land on every boundary many times over.
const N: usize = 25_000;

#[test]
fn word_matches_the_trit_model() {
    hush();
    let max = half(WORD_TRITS);
    let mut rng = Rng(0x7e1a_b17e);
    for i in 0..N {
        let (a, b) = (rng.pick(max), rng.pick(max));
        let (x, y) = (w(a), w(b));
        let ctx = || format!("case {i}: a={a} b={b}");

        let sum = low(a + b, WORD_TRITS);
        let diff = low(a - b, WORD_TRITS);
        let p = a * b;
        let pt = padded(p, DWORD_TRITS);
        let (plo, phi) = (value(&pt[..WORD_TRITS]), value(&pt[WORD_TRITS..]));
        chk!(wi(x.wrapping_add(y)), sum, "wrapping_add {}", ctx());
        chk!(wi(x.wrapping_sub(y)), diff, "wrapping_sub {}", ctx());
        chk!(wi(x.wrapping_mul(y)), plo, "wrapping_mul {}", ctx());
        let (lo, hi) = x.mul_wide(y);
        chk!((wi(lo), wi(hi)), (plo, phi), "mul_wide {}", ctx());

        let fits = |v: i128| (-max..=max).contains(&v);
        chk!(
            x.checked_add(y).map(wi),
            fits(a + b).then_some(a + b),
            "checked_add {}",
            ctx()
        );
        chk!(
            x.checked_sub(y).map(wi),
            fits(a - b).then_some(a - b),
            "checked_sub {}",
            ctx()
        );
        chk!(
            x.checked_mul(y).map(wi),
            fits(p).then_some(p),
            "checked_mul {}",
            ctx()
        );

        let (q, r) = trunc_div(a, b);
        // A zero divisor panics, the host's model of the machine's trap.
        let quotient = quiet(|| x.wrapping_div(y)).map(wi);
        chk!(quotient, (b != 0).then_some(q), "wrapping_div {}", ctx());
        let remainder = quiet(|| x.wrapping_rem(y)).map(wi);
        chk!(remainder, (b != 0).then_some(r), "wrapping_rem {}", ctx());
        chk!(
            x.checked_div(y).map(wi),
            (b != 0).then_some(q),
            "checked_div {}",
            ctx()
        );
        chk!(
            quiet(|| x / y).map(wi),
            (b != 0).then_some(q),
            "/ {}",
            ctx()
        );
        chk!(
            quiet(|| x % y).map(wi),
            (b != 0).then_some(r),
            "% {}",
            ctx()
        );

        // The operators: exact or abort under debug_assertions, wrap in release.
        let op = |exact: i128, wrapped: i128, got: Option<Word>, name: &str| {
            let want = if cfg!(debug_assertions) {
                fits(exact).then_some(exact)
            } else {
                Some(wrapped)
            };
            chk!(got.map(wi), want, "{name} {}", ctx());
        };
        op(a + b, sum, quiet(|| x + y), "+");
        op(a - b, diff, quiet(|| x - y), "-");
        op(p, plo, quiet(|| x * y), "*");
        chk!(wi(-x), -a, "neg {}", ctx());

        chk!(x.cmp(&y), cmp_trits(a, b), "cmp {}", ctx());
        chk!(x < y, cmp_trits(a, b).is_lt(), "lt {}", ctx());
        chk!(wi(x.min(y)), a.min(b), "min {}", ctx());
        chk!(wi(x.max(y)), a.max(b), "max {}", ctx());
        chk!(
            wi(x.tmin(y)),
            tritwise(a, b, WORD_TRITS, |s, t| s.min(t)),
            "tmin {}",
            ctx()
        );
        chk!(
            wi(x.tmax(y)),
            tritwise(a, b, WORD_TRITS, |s, t| s.max(t)),
            "tmax {}",
            ctx()
        );

        let n = (rng.next() % 32) as u32;
        let shl = if n as usize >= WORD_TRITS {
            0
        } else {
            low(a * pow3(n as usize), WORD_TRITS)
        };
        chk!(wi(x.shl_trits(n)), shl, "shl_trits {n} {}", ctx());
        chk!(
            wi(x.shr_trits(n)),
            drop_low(a, n as usize, WORD_TRITS),
            "shr_trits {n} {}",
            ctx()
        );

        chk!(
            x.to_u32().map(|v| v as i128),
            u32::try_from(a).ok().map(|v| v as i128),
            "to_u32 {}",
            ctx()
        );
        chk!(
            x.to_i32().map(|v| v as i128),
            i32::try_from(a).ok().map(|v| v as i128),
            "to_i32 {}",
            ctx()
        );
        chk!(
            x.to_usize().map(|v| v as i128),
            u32::try_from(a).ok().map(|v| v as i128),
            "to_usize {}",
            ctx()
        );

        // Wrapping construction from anywhere in an i64.
        let raw = rng.next() as u64 as i64;
        chk!(
            wi(Word::wrapping_new(raw)),
            low(raw as i128, WORD_TRITS),
            "wrapping_new {raw}"
        );
        chk!(
            Word::from_i64(raw).map(wi),
            fits(raw as i128).then_some(raw as i128),
            "from_i64 {raw}"
        );
    }
}

#[test]
fn shifts_by_every_count_at_the_edges() {
    let max = half(WORD_TRITS);
    for a in [
        max,
        -max,
        max - 1,
        -max + 1,
        1,
        -1,
        0,
        13,
        -14,
        3_812_798_742_492 / 3,
    ] {
        for n in (0..=40u32).chain([u32::MAX, i32::MAX as u32, i32::MAX as u32 + 1]) {
            let shl = if n as usize >= WORD_TRITS {
                0
            } else {
                low(a * pow3(n as usize), WORD_TRITS)
            };
            chk!(wi(w(a).shl_trits(n)), shl, "shl {a} by {n}");
            chk!(
                wi(w(a).shr_trits(n)),
                drop_low(a, n as usize, WORD_TRITS),
                "shr {a} by {n}"
            );
        }
    }
}

// lt, le, gt and ge are Word's own, not core's defaults over cmp: every
// pair of edges, equal pairs included, must answer as cmp does.
#[test]
fn comparisons_agree_with_cmp_at_the_edges() {
    let max = half(WORD_TRITS);
    let edges = [max, -max, max - 1, -max + 1, 1, -1, 0, 13, -14];
    for a in edges {
        for b in edges {
            let (x, y) = (w(a), w(b));
            let o = x.cmp(&y);
            chk!(o, cmp_trits(a, b), "cmp {a} {b}");
            chk!(x < y, o.is_lt(), "lt {a} {b}");
            chk!(x <= y, o.is_le(), "le {a} {b}");
            chk!(x > y, o.is_gt(), "gt {a} {b}");
            chk!(x >= y, o.is_ge(), "ge {a} {b}");
        }
    }
}

#[test]
fn dword_matches_the_trit_model() {
    hush();
    let max = half(DWORD_TRITS);
    let wmax = half(WORD_TRITS);
    let mut rng = Rng(0xd0_0b1e);
    for i in 0..N {
        let (a, b) = (rng.pick(max), rng.pick(max));
        let (x, y) = (DWord::new(a), DWord::new(b));
        let ctx = || format!("case {i}: a={a} b={b}");
        let fits = |v: i128| (-max..=max).contains(&v);
        // a × b modulo 3^54 by digit convolution; terms at 3^54 and
        // above vanish, the rest sum inside an i128.
        let (ta, tb) = (padded(a, DWORD_TRITS), padded(b, DWORD_TRITS));
        let mut conv = 0i128;
        for k in 0..DWORD_TRITS {
            let c: i128 = (0..=k).map(|j| ta[j] as i128 * tb[k - j] as i128).sum();
            conv += c * pow3(k);
        }
        let prod = low(conv, DWORD_TRITS);
        let sum = low(a + b, DWORD_TRITS);
        let diff = low(a - b, DWORD_TRITS);
        let exact = a.checked_mul(b);
        chk!(x.wrapping_add(y), DWord::new(sum), "wrapping_add {}", ctx());
        chk!(
            x.wrapping_sub(y),
            DWord::new(diff),
            "wrapping_sub {}",
            ctx()
        );
        chk!(
            x.wrapping_mul(y),
            DWord::new(prod),
            "wrapping_mul {}",
            ctx()
        );
        chk!(
            x.checked_add(y),
            fits(a + b).then(|| DWord::new(a + b)),
            "checked_add {}",
            ctx()
        );
        chk!(
            x.checked_sub(y),
            fits(a - b).then(|| DWord::new(a - b)),
            "checked_sub {}",
            ctx()
        );
        chk!(
            x.checked_mul(y),
            exact.filter(|&v| fits(v)).map(DWord::new),
            "checked_mul {}",
            ctx()
        );
        let op = |ok: Option<i128>, wrapped: i128, got: Option<DWord>, name: &str| {
            let want = if cfg!(debug_assertions) {
                ok.map(DWord::new)
            } else {
                Some(DWord::new(wrapped))
            };
            chk!(got, want, "{name} {}", ctx());
        };
        op(fits(a + b).then_some(a + b), sum, quiet(|| x + y), "+");
        op(fits(a - b).then_some(a - b), diff, quiet(|| x - y), "-");
        op(exact.filter(|&v| fits(v)), prod, quiet(|| x * y), "*");
        let (q, r) = trunc_div(a, b);
        chk!(
            quiet(|| x / y),
            (b != 0).then(|| DWord::new(q)),
            "/ {}",
            ctx()
        );
        chk!(
            quiet(|| x % y),
            (b != 0).then(|| DWord::new(r)),
            "% {}",
            ctx()
        );
        chk!(x < y, a < b, "lt {}", ctx());
        chk!(-x, DWord::new(-a), "neg {}", ctx());
        chk!(
            x.tmin(y),
            DWord::new(tritwise(a, b, DWORD_TRITS, |s, t| s.min(t))),
            "tmin {}",
            ctx()
        );
        chk!(
            x.tmax(y),
            DWord::new(tritwise(a, b, DWORD_TRITS, |s, t| s.max(t))),
            "tmax {}",
            ctx()
        );
        let n = (rng.next() % 60) as u32;
        chk!(
            x.shl_trits(n),
            DWord::new(push_low(a, n as usize, DWORD_TRITS)),
            "shl_trits {n} {}",
            ctx()
        );
        chk!(
            x.shr_trits(n),
            DWord::new(drop_low(a, n as usize, DWORD_TRITS)),
            "shr_trits {n} {}",
            ctx()
        );
        let wa = rng.pick(wmax);
        chk!(DWord::from(w(wa)).to_word(), Some(w(wa)));
        chk!(
            x.to_word().map(wi),
            (-wmax..=wmax).contains(&a).then_some(a),
            "to_word {}",
            ctx()
        );
        let raw = (rng.next() as i128) << (rng.next() % 40) as u32;
        chk!(
            DWord::wrapping_new(raw),
            DWord::new(low(raw, DWORD_TRITS)),
            "wrapping_new {raw}"
        );
    }
}

#[test]
fn tryte_matches_the_trit_model() {
    hush();
    let max = half(TRYTE_TRITS);
    let mut rng = Rng(0x7);
    for i in 0..N {
        let (a, b) = (rng.pick(max), rng.pick(max));
        let (x, y) = (Tryte::new(a as i32), Tryte::new(b as i32));
        let t = |v: i128| Tryte::new(v as i32);
        let ctx = || format!("case {i}: a={a} b={b}");
        let fits = |v: i128| (-max..=max).contains(&v);
        chk!(
            x.wrapping_add(y),
            t(low(a + b, TRYTE_TRITS)),
            "wrapping_add {}",
            ctx()
        );
        chk!(
            x.wrapping_sub(y),
            t(low(a - b, TRYTE_TRITS)),
            "wrapping_sub {}",
            ctx()
        );
        chk!(
            x.wrapping_mul(y),
            t(low(a * b, TRYTE_TRITS)),
            "wrapping_mul {}",
            ctx()
        );
        chk!(
            x.checked_add(y),
            fits(a + b).then(|| t(a + b)),
            "checked_add {}",
            ctx()
        );
        chk!(
            x.checked_sub(y),
            fits(a - b).then(|| t(a - b)),
            "checked_sub {}",
            ctx()
        );
        chk!(
            x.checked_mul(y),
            fits(a * b).then(|| t(a * b)),
            "checked_mul {}",
            ctx()
        );
        let (q, r) = trunc_div(a, b);
        let quotient = quiet(|| x.wrapping_div(y));
        chk!(quotient, (b != 0).then(|| t(q)), "wrapping_div {}", ctx());
        let remainder = quiet(|| x.wrapping_rem(y));
        chk!(remainder, (b != 0).then(|| t(r)), "wrapping_rem {}", ctx());
        let want = |exact: i128| {
            if cfg!(debug_assertions) {
                fits(exact).then(|| t(exact))
            } else {
                Some(t(low(exact, TRYTE_TRITS)))
            }
        };
        chk!(quiet(|| x + y), want(a + b), "+ {}", ctx());
        chk!(quiet(|| x - y), want(a - b), "- {}", ctx());
        chk!(quiet(|| x * y), want(a * b), "* {}", ctx());
        chk!(quiet(|| x / y), (b != 0).then(|| t(q)), "/ {}", ctx());
        chk!(quiet(|| x % y), (b != 0).then(|| t(r)), "% {}", ctx());
        chk!(x < y, a < b);
        chk!(Tryte::try_from_word(w(a)), Some(x));
        chk!(
            x.to_u8().map(|v| v as i128),
            u8::try_from(a).ok().map(|v| v as i128)
        );
        let wraw = rng.pick(half(WORD_TRITS));
        chk!(
            Tryte::try_from_word(w(wraw)),
            fits(wraw).then(|| t(wraw)),
            "try_from_word {wraw}"
        );
        let raw = rng.next() as u32 as i32;
        chk!(
            Tryte::wrapping_new(raw),
            t(low(raw as i128, TRYTE_TRITS)),
            "wrapping_new {raw}"
        );
    }
}
