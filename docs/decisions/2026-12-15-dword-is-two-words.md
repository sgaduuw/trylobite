# 2026-12-15 · `DWord` is two words (#299)

This reverses ruling 2 of trynum's PR 3 (2026-12-06), "`DWord` is
backed by `i128`". That ruling waited for a hot user, and sh's
`$((...))` became one (#223): on the `i128`, `$((5 + 5))` cost 274,182
steps where an `i64` cost 10,800, and sh grew past its recorded pages.
The translator carries an `i128` as four limbs and divides through
128-bit helper routines (`ll$sdiv128` and the like).

`DWord` is now `hi × 3^27 + lo`, two `Word`s, so every operation is word
instructions. `hi` is the first field, so the derived order is the
numeric one. Carries come from comparisons, a product from `mul_wide`,
and division is long division in base 3. The API did not change.
Measured against the `i128`:

- `$((5 + 5))`: 274,182 to 11,656 steps. sh (with #223's PR 5) is back
  on its recorded pages, 105,447 trytes.
- `rfact 25`: 7,438,629 to 913,803 steps. rfact, uptime and top are
  each 900 to 1,600 trytes smaller.

`DWord::new` still takes an `i128`. Called at run time, it brings the
128-bit helpers back, so it belongs in a const; trystd's clock constants
are consts for this reason. top still gets the helpers through
`HartInfo::time_w`, which converts an `i64`. #223's PR 6, the time
calls, builds that `DWord` from the kernel's two words instead.
