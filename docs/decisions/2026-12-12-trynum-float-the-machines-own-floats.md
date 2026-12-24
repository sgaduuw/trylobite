# 2026-12-12 · trynum::Float, the machine's own floats (#263)

detrytus has ternary float instructions (isa.md 7.11) and builtins for
them in `detrytus ll` (sgaduuw/detrytus#118, pinned at a633d02), so
trylobite's two float programs can leave Rust's binary `f32` and `f64`,
and with them the coprocessor every process pays for. The first step
is the type.

- **`Float` is a word**, private inside, as `Word` is: `+ - * /`,
  `sqrt`, `mul_add`, `min` and `max` are the instructions; `==`, `<`
  and `<=` are `feq`, `flt` and `fle`, a NaN unordered, so it is
  `PartialEq` and `PartialOrd` only, and `total_cmp` is `fcmp`.
  `classify` is `fclass` as core's `FpCategory`. `from_word` is
  `fcvt.f.i`; `to_word` truncates and saturates as Rust's `as` does
  (`fcvt.i.f.rtz`), `to_word_round` rounds (`fcvt.i.f`). Negation is
  `0 − x`, as isa.md says. `from_trits` and `to_trits` reach the
  encoding, named for trits rather than `f64`'s bits.
- **The host's model follows the emulator's structure**
  (`crates/trynum/src/float_host.rs` after detrytus
  `rust/core/src/float.rs`: the quotient's and the root's precision, the
  nearest root, the bottom-of-range rule, the far-apart sum), in exact
  arithmetic: each operation forms its exact result as an integer, a
  power of three and the sign of what lies below, and rounds it once.
  The independent oracle is `tests/ternary_float.py`, exact fractions
  from the specification (below). Held to its answers on 2026-12-12:
  this host model (trynum built for the host) on all 300,000 of
  Granny's adversarial operations, in review; and the machine's float
  instructions (`tests/rfloat.rs` on detrytus) on all 152,000 lines of
  38 fresh 4,000-line runs of her generator, 15,200 of them `show`.
  A tie can only come from a
  quotient, whose truncated quotient already lies toward zero, so the
  model has no tie branch (one written first was found dead by
  disabling it).
- **Three implementations, one file.** `tests/ternary_float.py` models
  7.11 again in Python fractions, from the specification: nearest
  float, ties toward zero, the bottom-of-range exception falling out of
  "nearest" with no case of its own. Its answers to 3,925 operations
  (every class of float, the rounding edges, two encodings no operation
  makes, random operands) are `crates/trynum/tests/floats.txt`. trynum's
  host test checks every line, and `tests/test_float.py` runs the same
  lines through `tests/rfloat.rs` on detrytus (10.7 million steps) and
  checks the file is still what the model gives. All three agreed on
  first contact; the model also gives the words detrytus's own tests
  worked out by hand (½, 2.7, √2, the `fma` residue).
- **Each case earns its place by a broken model.** Disabling the
  bottom-of-range exception fails 14 lines and three unit tests;
  rounding a square root from the floor of its 27-trit root instead of
  the nearest failed nothing until a search found three roots whose
  dropped trits are all `+` with more than half left over, now cases.
  ½ itself is not the exception: 0.+++… truncates straight to E = −1's
  largest. The exception's cases are sums 4/9, 1/3 (a tie) and 2/9 of
  a place under 0.5's E = 0 bottom, and the overflow edge, one place
  over the largest float, which ties and stays finite.
- **The instructions are used**: `tests/test_float.py` finds each of the
  16 in rfloat's translation, so the guest cannot be running the host's
  model.
