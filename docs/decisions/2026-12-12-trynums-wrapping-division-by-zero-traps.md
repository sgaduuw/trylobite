# 2026-12-12 · trynum's wrapping division by zero traps (#266)

detrytus ISA 0.16 (sgaduuw/detrytus#134) makes `div` and `rem` by zero
trap with cause +10, where they gave 0 and the dividend. trynum's
`Word::wrapping_div` and `wrapping_rem` are those instructions, so the
choice was to check for zero first and keep the old results, or let
them fail as Rust's own `i64::wrapping_div` does.

- **They fail.** On detrytus the `div` traps, with no extra code: the
  process gets SIGFPE, and at its default ends as a fault with cause
  10. On the host, sys.rs's model panics (`a / b`), Rust's "attempt to
  divide by zero". A zero check would cost a branch per division for a
  result nobody asked for; `checked_div` is there for code that means
  to handle zero.
- **`Tryte` follows**, as its division is documented as the machine's:
  `wrapping_div` and `wrapping_rem` are now plain `/` and `%`, which
  panic on zero on the host and on detrytus alike (rustc checks first).
- **`/` and `%` keep their own check** (ruling 4 of 2026-12-06), so a
  panic names `Word` or `Tryte`; only the `wrapping_*` results for zero
  changed.
- **The checks:** host tests that each panics on zero, the trit model
  (crates/trynum/tests/model.rs) expecting a panic for a zero divisor,
  and on detrytus `rtrynum div0`, which must end as a fault with cause
  10 (tests/test_trynum.py). rtrynum's three lines for a zero divisor
  are gone.
- **The word chain** (`test_word_chain_fuses_on_detrytus`) now ends in
  no split at all: since detrytus#123 a word a local function returns
  crosses in one register.
