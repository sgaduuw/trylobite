//! The word operations, the one place in the crate that knows the target.
//!
//! On detrytus each is a builtin the translator turns into one instruction
//! (detrytus docs/rust.md, "Words and the machine"); on the host each is
//! plain Rust that gives the same result, edges included, so that host
//! tests check what the machine will do. The types above call these and
//! never look at the target themselves.
//!
//! Every argument is a value in a word's range: the types guarantee it,
//! and the builtins, like the instructions, assume it.

/// ±(3^27 − 1)/2, the largest word.
pub(crate) const WORD_MAX: i64 = 3_812_798_742_493;
/// 3^27, the number of words.
pub(crate) const WORD_MOD: i64 = 7_625_597_484_987;

/// `v` reduced into a word's balanced range, as the ISA's `wrap` does.
/// Reducing with `rem_euclid` first keeps every step inside an `i64`.
#[inline]
pub(crate) const fn wrap(v: i64) -> i64 {
    let r = v.rem_euclid(WORD_MOD);
    if r > WORD_MAX { r - WORD_MOD } else { r }
}

#[cfg(target_arch = "riscv32")]
mod imp {
    // SAFETY: these are not functions but names the translator replaces
    // with one instruction each; the signatures are detrytus docs/rust.md's.
    unsafe extern "C" {
        #[link_name = "detrytus.wadd"]
        fn b_wadd(a: i64, b: i64) -> i64;
        #[link_name = "detrytus.wsub"]
        fn b_wsub(a: i64, b: i64) -> i64;
        #[link_name = "detrytus.wmul"]
        fn b_wmul(a: i64, b: i64) -> i64;
        #[link_name = "detrytus.wmulh"]
        fn b_wmulh(a: i64, b: i64) -> i64;
        #[link_name = "detrytus.wdiv"]
        fn b_wdiv(a: i64, b: i64) -> i64;
        #[link_name = "detrytus.wrem"]
        fn b_wrem(a: i64, b: i64) -> i64;
        #[link_name = "detrytus.wcmp"]
        fn b_wcmp(a: i64, b: i64) -> i32;
        #[link_name = "detrytus.wmin"]
        fn b_wmin(a: i64, b: i64) -> i64;
        #[link_name = "detrytus.wmax"]
        fn b_wmax(a: i64, b: i64) -> i64;
        #[link_name = "detrytus.tmin"]
        fn b_tmin(a: i64, b: i64) -> i64;
        #[link_name = "detrytus.tmax"]
        fn b_tmax(a: i64, b: i64) -> i64;
        #[link_name = "detrytus.wsh"]
        fn b_wsh(w: i64, n: i32) -> i64;
    }

    // SAFETY (for every wrapper below): each builtin is a single
    // instruction on registers, with no memory access and no undefined
    // input. A zero divisor to `wdiv` or `wrem` traps (cause +10,
    // detrytus isa.md 7.1): the call does not come back, as a panic's
    // would not, unless a SIGFPE handler moves the thread on.

    #[inline]
    pub(crate) fn wadd(a: i64, b: i64) -> i64 {
        // SAFETY: a register-only instruction; see above.
        unsafe { b_wadd(a, b) }
    }
    #[inline]
    pub(crate) fn wsub(a: i64, b: i64) -> i64 {
        // SAFETY: a register-only instruction; see above.
        unsafe { b_wsub(a, b) }
    }
    #[inline]
    pub(crate) fn wmul(a: i64, b: i64) -> i64 {
        // SAFETY: a register-only instruction; see above.
        unsafe { b_wmul(a, b) }
    }
    #[inline]
    pub(crate) fn wmulh(a: i64, b: i64) -> i64 {
        // SAFETY: a register-only instruction; see above.
        unsafe { b_wmulh(a, b) }
    }
    #[inline]
    pub(crate) fn wdiv(a: i64, b: i64) -> i64 {
        // SAFETY: a register-only instruction; ÷0 traps, see above.
        unsafe { b_wdiv(a, b) }
    }
    #[inline]
    pub(crate) fn wrem(a: i64, b: i64) -> i64 {
        // SAFETY: a register-only instruction; ÷0 traps, see above.
        unsafe { b_wrem(a, b) }
    }
    #[inline]
    pub(crate) fn wcmp(a: i64, b: i64) -> i32 {
        // SAFETY: a register-only instruction; see above.
        unsafe { b_wcmp(a, b) }
    }
    #[inline]
    pub(crate) fn wmin(a: i64, b: i64) -> i64 {
        // SAFETY: a register-only instruction; see above.
        unsafe { b_wmin(a, b) }
    }
    #[inline]
    pub(crate) fn wmax(a: i64, b: i64) -> i64 {
        // SAFETY: a register-only instruction; see above.
        unsafe { b_wmax(a, b) }
    }
    #[inline]
    pub(crate) fn tmin(a: i64, b: i64) -> i64 {
        // SAFETY: a register-only instruction; see above.
        unsafe { b_tmin(a, b) }
    }
    #[inline]
    pub(crate) fn tmax(a: i64, b: i64) -> i64 {
        // SAFETY: a register-only instruction; see above.
        unsafe { b_tmax(a, b) }
    }
    #[inline]
    pub(crate) fn wsh(w: i64, n: i32) -> i64 {
        // SAFETY: a register-only instruction; any count is defined.
        unsafe { b_wsh(w, n) }
    }
}

#[cfg(not(target_arch = "riscv32"))]
mod imp {
    use super::{WORD_MAX, WORD_MOD, wrap};

    /// The trits of a word in a full word's width.
    const TRITS: i32 = 27;

    // Two words' sum or difference stays within ±2 × WORD_MAX, well
    // inside an i64, so it can be computed exactly and then wrapped.
    #[inline]
    pub(crate) fn wadd(a: i64, b: i64) -> i64 {
        wrap(a + b)
    }
    #[inline]
    pub(crate) fn wsub(a: i64, b: i64) -> i64 {
        wrap(a - b)
    }

    // A product reaches WORD_MAX², about 1.5 × 10^25, past an i64, so it
    // is formed in an i128 and split as the machine splits it.
    #[inline]
    fn product(a: i64, b: i64) -> (i64, i64) {
        let p = i128::from(a) * i128::from(b);
        let m = i128::from(WORD_MOD);
        let r = p.rem_euclid(m);
        let lo = if r > i128::from(WORD_MAX) { r - m } else { r };
        // `p − lo` is an exact multiple of 3^27, and the quotient is at
        // most WORD_MAX² / 3^27 < WORD_MAX, so it fits an i64.
        let hi = (p - lo) / m;
        (narrow(lo), narrow(hi))
    }
    #[inline]
    fn narrow(v: i128) -> i64 {
        match i64::try_from(v) {
            Ok(n) => n,
            Err(_) => unreachable!(),
        }
    }
    #[inline]
    pub(crate) fn wmul(a: i64, b: i64) -> i64 {
        product(a, b).0
    }
    #[inline]
    pub(crate) fn wmulh(a: i64, b: i64) -> i64 {
        product(a, b).1
    }

    // Rust's `/` truncates and `%` takes the dividend's sign, as `div`
    // and `rem` do. The balanced range is symmetric, so MIN / −1 is MAX
    // and nothing overflows. ÷0 panics, where the instructions trap.
    #[inline]
    pub(crate) fn wdiv(a: i64, b: i64) -> i64 {
        a / b
    }
    #[inline]
    pub(crate) fn wrem(a: i64, b: i64) -> i64 {
        a % b
    }

    #[inline]
    pub(crate) fn wcmp(a: i64, b: i64) -> i32 {
        if a < b {
            -1
        } else if a > b {
            1
        } else {
            0
        }
    }
    #[inline]
    pub(crate) fn wmin(a: i64, b: i64) -> i64 {
        if a < b { a } else { b }
    }
    #[inline]
    pub(crate) fn wmax(a: i64, b: i64) -> i64 {
        if a > b { a } else { b }
    }

    /// The lowest balanced trit of `v`, −1, 0 or +1.
    #[inline]
    fn low_trit(v: i64) -> i64 {
        (v + 1).rem_euclid(3) - 1
    }

    /// Combine two words trit by trit with `f`, lowest trit first.
    #[inline]
    fn tritwise(mut a: i64, mut b: i64, f: fn(i64, i64) -> i64) -> i64 {
        let mut out = 0;
        let mut place = 1;
        for _ in 0..TRITS {
            let (ta, tb) = (low_trit(a), low_trit(b));
            out += f(ta, tb) * place;
            a = (a - ta) / 3;
            b = (b - tb) / 3;
            place *= 3;
        }
        out
    }
    #[inline]
    pub(crate) fn tmin(a: i64, b: i64) -> i64 {
        tritwise(a, b, wmin)
    }
    #[inline]
    pub(crate) fn tmax(a: i64, b: i64) -> i64 {
        tritwise(a, b, wmax)
    }

    /// `sh`: left by `n` trits is `wrap(w × 3^n)`; right drops the low
    /// trits, which rounds to nearest (3^n is odd, so there are no ties);
    /// 27 or more either way gives 0 (detrytus isa.md 7.3).
    #[inline]
    pub(crate) fn wsh(w: i64, n: i32) -> i64 {
        if n >= TRITS || n <= -TRITS {
            return 0;
        }
        let d = 3_i64.pow(n.unsigned_abs());
        if n >= 0 {
            // `w × 3^n` can pass an i64; the reduction works on the i128.
            let r = (i128::from(w) * i128::from(d)).rem_euclid(i128::from(WORD_MOD));
            wrap(narrow(r))
        } else {
            (w + (d - 1) / 2).div_euclid(d)
        }
    }
}

pub(crate) use imp::{tmax, tmin, wadd, wcmp, wdiv, wmax, wmin, wmul, wmulh, wrem, wsh, wsub};
