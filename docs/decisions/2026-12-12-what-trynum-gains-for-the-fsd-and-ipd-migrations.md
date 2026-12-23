# 2026-12-12 · What trynum gains for the fsd and ipd migrations (#222, PR 1)

#222 moves fsd and ipd onto trynum. Its survey (PR 1 of 3) listed what the
crate lacked; this change adds exactly that, with no consumer but the
tests. PR 2 migrates fsd and PR 3 ipd.

- **Word and B32 in both directions.** `From<B32> for Word` (exact: 2^32
  is far inside a word) and `B32::from_word -> Option<B32>`, which is
  `None` for a word that is negative or past `u32::MAX`, as `Word::to_u32`
  is, so a client's out-of-range address or mode is an error to answer.
  `B32::wrapping_from_word` is the second form, the value modulo 2^32, for
  a counter that is binary by definition (a sequence number seeded from the
  clock); on detrytus it is one `rem` by 2^32, a compare and, for a
  negative remainder, an `add` of 2^32: 19 instructions in all with the
  joins and the cast, no call, not the 64-bit remainder
  `Word::wrapping_new` calls. (It used `rem_euclid` first, which added a
  run-time `abs` of the constant: 2 instructions more on the negative
  path.) Both exist because the survey found both uses; neither is a
  default for the other, and the checked form is the one to reach for.
- **B32 and B64 shifts take a `usize`** (they took a `u32`), as `bit`
  already does. Every caller passed a literal, so none changed; the count
  past the width still gives 0, and for a count known only at run time
  that needs detrytus#151 (pin da5c615): before it, a `shl` past 32
  divided by zero and trapped. Rotates keep their `u32`, as core's do.
- **`Word::abs` and `Word::rem_euclid`**, with `wrapping_div`'s rules:
  nothing overflows (the range is symmetric, `MIN.abs()` is `MAX`), and a
  zero divisor traps on detrytus and panics on the host.
- **`Neg for Word` is `#[inline(always)]`.** Measured on the fsd
  translation at 0bc6964, `<Word as Neg>::neg` was called 3 times (2 from
  `Server::enter`, 1 from `Server::stat`); with the attribute, none. No
  other trynum-owned function is called out of line from fsd; what is left
  is core's generics over `Word` (`Range::contains`, `&Word`'s `le` and
  `lt`, `[Word]::contains`, `array::IntoIter<Tryte, 3>::next`), which
  trynum cannot mark. `abs` and `From<B32>` are always inline too, by the
  same reason (one or two instructions).
- **`Tryte::from_i32_unchecked`** (`unsafe`, the twin of
  `Word::from_i64_unchecked`; #220 deferred it): for the three trytes of a
  `tex`, where nine trits are in range by construction. Debug builds
  assert the range.
- **Checked by the translation**, in `tests/test_trynum.py`: each new
  operation, in a function of its own in `tests/rtrynum.rs`, reaches no
  call (no trynum function, no `wrapping_new`, no `ll$` helper), and the
  unchecked tryte has no branch where `Tryte::new` has one.
