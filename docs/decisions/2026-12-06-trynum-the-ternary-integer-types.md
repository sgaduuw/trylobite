# 2026-12-06 · trynum, the ternary integer types (PR 3)

PR 3 of #210 adds `lib/rust/trynum` and moves the detrytus pin to
`0b24c70`, whose `detrytus.*` word builtins make each of `Word`'s
operations one instruction on the word (sgaduuw/detrytus#110); the
limbs a word crosses a function boundary in are joined and split
around it (docs/rust-subset.md, the integer rule). The owner chose to ship the
crate and the pin alone: nothing uses the types yet; the kernel's
`type Word = i64` and #208 go with the migration PRs. The plan is
`docs/superpowers/plans/2026-12-06-trynum.md`; its rulings, which the
spec left to the builder:

1. **The crate is named `trynum`.** It sits beside `trystd`, laid out
   the same way, and a program gets it the same way (below).
2. **`DWord` is backed by `i128`.** The translator carries an `i128` as
   four limbs with helpers: correct and simple, but slow. Nothing uses
   `DWord` yet; a version built from two `Word`s is worth measuring only
   once a real user is hot. If wrong, the cost is a rewrite inside the
   crate; the API stays.
3. **`Tryte` is backed by `i32`, `Trit` by `i8`.** An `i16` would go
   through the translator's 2-byte load helper (`ll$ld2`), a call; an
   `i32` is one `bld`. Rust lays a `Tryte` out in 4 trytes instead of 2,
   which does not matter under rustc, and the subset compiler will lay it
   out as one. If wrong, the cost is memory in structs of many trytes.
4. **Division by zero aborts,** in every build, on host and detrytus:
   `/` and `%` check the divisor first rather than return the machine's
   silent 0. `wrapping_div` (0) and `wrapping_rem` (the dividend), and
   `checked_div`, are for code that means otherwise. If wrong, a branch
   per division.
5. **`Ord` comes from `wcmp` on detrytus** and from `i64::cmp` on the
   host, so an ordering is the machine's `cmp` (plus a `band` on its
   result). `==` is the derived `i64` comparison, about the same cost.

And one from review of the crate:

- **`Debug` through a `debug` feature,** enabled only under
  `[dev-dependencies]`. trynum's own `cfg(test)` does not reach a
  dependent's tests, which need `Debug` to `assert_eq!` trynum values; a
  feature named only in dev-dependencies is on in host test builds and
  off in everything built for detrytus, so the subset's `derive-debug`
  ruling ([The guest test programs and
  `derive-debug`](2026-12-06-the-guest-test-programs-and-derive-debug.md))
  holds. docs/rust-subset.md shows the two lines.

**On detrytus, the host's answers** (`tests/rtrynum.rs`,
`tests/test_trynum.py`, the first run of trynum's riscv32 path). The
guest program prints 122 results: every edge of the plan's Review
Focus 1 (`Word::MAX + 1` wrapping to `MIN` in a release build, the same
at a tryte's ±9,841), division and remainder signs, ÷0 through the
wrapping and checked forms, `checked_*` at the edges, `mul_wide` at
±`WORD_MAX`, trit-wise `tmin`/`tmax`, trit shifts, `Ord` on negatives
(and core's sort over it, which reads `wcmp`'s −1 through an `i32`),
the checked narrowings' `None` cases, and some `DWord`, `B32` and
`B64`. The test works each value out in Python from the rules, never
from the guest, and they agree. The program has no subset counts: it
prints digit by digit through `Word` and one `write_all`, since the
`print!` family counts as `fmt-macro`. `tools/fs.py` gives it the crate
as it gives `trystd`'s companions: `trynum` is in `LIBRARIES`, added to a
program's project when its source names `trynum::`.

**The builtins are used** (Review Focus 5), checked in the translated
assembly: `test_word_add_is_one_instruction_on_detrytus` takes
rtrynum's `add_words` (`a + b`) and everything it calls. Through the
builtin that is 23 instructions, straight through: the two arguments
joined from their limbs, the one `add`, and the split. With `sys.rs`'s
cfg forced to the host path (tried, then put back) it is 271, calling
`ll$srem64`, `ll$mul64`, `ll$udiv64` and `ll$urem64`, with branches; the
test fails on that, as it should.

**Inlined into the caller** (found writing the guest test, fixed in
review). Without `#[inline]`, rustc inlined only the thinnest wrappers
(`Add::add` into its caller) and called the rest across the crate
boundary: in rtrynum `Word::new` was called 77 times, and each `Word`
operation was a call that joined its arguments' limbs and split the
result around the one instruction, so chains of builtins never fused.
A Word `a + b` was a call plus 23 instructions against 9 inline for an
`i64` add, so a migrated kernel would have got slower. Now every small
method of the six types and every wrapper in `sys.rs` is `#[inline]`
(not the extern declarations, and not `DWord`'s `i128` `wrap`, `split`
and `wrapping_mul`, which are long). rtrynum went from 10,061
instructions with 271 calls into trynum to 7,964 with 5 (`DWord`'s, and
core's sort instance); `add_words` from 23 instructions to 17, and
`(a + b) * c - a` from 77 with three calls to 27, straight through with
one split. `test_word_chain_fuses_on_detrytus` holds that: no call, one
`bsh`. `make benchmark` was unchanged, 195,232,197 steps before and
after: nothing in it uses trynum yet.

**Inlining let rustc answer for the machine** (found in the final
review). With trynum inlined, LLVM folded every non-builtin operation on
rtrynum's constant inputs at build time: the Tryte, Trit, `DWord`,
binary and narrowing lines, `wrapping_new` and `from_i64` reported
rustc's answers, not detrytus's (Tryte's modulus, 19683, appeared 6
times in the translation before the inlining and 0 after). The builtins
are opaque calls, so the Word lines still ran. rtrynum now reads those
operands through `opaque`, a volatile read, so they run on the machine
(19683 appears 8 times again); `test_tryte_arithmetic_runs_on_detrytus`
and `test_binary_arithmetic_runs_on_detrytus` guard it. A guest test
that checks a library on constants has to hide them from the compiler.
