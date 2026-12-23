# 2026-12-12 · A Float in decimal: the shortest that reads back (#263)

`rsqrt` printed its `f64` roots with `{}`, the shortest decimal that
reads back as the same float; the owner chose the same for `Float`
(over a fixed number of digits), so a program prints one with `say!`
as it prints a `Word`.

- **What it writes:** the fewest significant digits that round back,
  under 7.11's nearest, to the same float; of those, the nearest to it,
  and on an exact tie the one toward zero, as the format's own ties go.
  Positional with no exponent and no `.0` on a whole number, as Rust's
  `{}`; `NaN`, `inf`, `-inf`. The smallest subnormal is "0." and 182
  zeros and a 2, so a line can take 187 bytes; `LINE_MAX` is 512.
- **How:** Burger and Dybvig's free-format digit generation
  (`crates/trynum/src/decimal.rs`), exact over a bignum of 44 16-bit
  limbs, enough for the 10^186 it needs. The interval of reals that
  round to a float is lopsided in two places, which the algorithm takes
  as two small integers: at the bottom of an exponent's range (the float
  below is 2/3 of a place down) and at `M_MAX` (the float above is two
  places up). Its low end, toward zero, rounds to the float below and is
  excluded; its high end rounds to the float and is included. A
  significand is a `Word` and a place an `i32` there, since an `i64`
  multiplication or division is a helper call on detrytus.
- **Checked against brute force:** `tests/ternary_float.py`'s `shortest`
  tries the nearest two multiples of each power of ten from the top,
  rounding each back with the model, an algorithm unlike the Rust one.
  808 floats (every class, powers of 3 and 10 across the range, both
  lopsided significands at 34 exponents, square roots, random ones)
  agree on the host and on detrytus (45.1 million steps for them all).
  Every answer, parsed, rounds back to its float in the model.
- **Which rules the cases pin:** breaking either lopsided end fails 6
  and 11 lines, and leaving an unnormalised encoding unnormalised 1.
  Choosing the upper of two decimals on a tie failed nothing until a
  search found floats exactly half way between two shortest decimals
  (47,071,589,535 between ...530 and ...540), now six cases. Whether an
  end is in or out of the interval cannot be seen: an end is
  `X · 3^(q−1)/2` with `X` odd or without a factor 5, so no decimal of
  the digits in question lands on one (the search that found the ties
  found none), and flipping either inclusion changes no answer.
