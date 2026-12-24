# 2026-12-08 · tryfs on trynum's types (#220)

#220 moves `crates/tryfs`, the filesystem core fsd, fsck and the host
tool share, onto trynum's types, in two pull requests (stages 1 to 7,
then 8 to 18). The plan, with each stage's figures, is
`docs/superpowers/plans/2026-12-06-tryfs-migration.md`.

- **What moved.** Every number tryfs keeps on the disk is a `Word`:
  block and inode numbers, sizes, times, sums, sequence numbers, keys
  and errors. Positions inside a block stay `usize`. The crate reads
  layout constants from `consts.rs`, values as `Word` and offsets as
  `usize`; `tryfs::layout` keeps the `i64`s for callers. Names are
  `&[Tryte]`. The checker returns `CheckError` values, written out by
  `describe` instead of `format!`, and keeps sorted `Vec`s instead of
  B-trees. `write_block` takes its fill as a generic, not `dyn`.
  tryfs's subset counts are 0, apart from the host-only `mem.rs`,
  which is exempt.
- **Callers convert at their edge.** fsd, fsck and the host tool keep
  their own integers, except that fsd holds inode numbers as `Word`.
- **Conversions cost nothing in a release build.** `index` and `word`
  in `consts.rs` carry every conversion between a word and a position,
  checked by `debug_assert` only: a release check cost fsd 6% of its
  steps. fsd's and fsck's `Store` read words with
  `Word::from_i64_unchecked`, since a range check there cost about 19.5%.
- **Comparisons stay ternary.** `Word`'s order stays `wcmp`'s (trynum's
  ruling 5), so a `Word` stays on the machine's ternary operations; the
  owner accepts reasonable costs for that. The ruling's cost claim does
  not hold under today's translator: each operand of a builtin is
  joined from two 32-bit limbs first (9 instructions), and the builtin
  is an opaque call, so LLVM cannot hoist or merge a comparison as it
  did an `i64` one. trynum's `cmp`, `partial_cmp`, `lt`, `le`, `gt` and
  `ge` are `#[inline(always)]`. tryfs hoists `walk`'s level test by
  hand and spells out its hot range checks: a `Word` range's `contains`
  stays a call through core's `&Word` comparisons at fsd's opt-level.
- **Numbers,** against the base: boot +0.22%, creating 2,000 entries
  -2.38%, listing them -0.12%, 1,000 lookups +0.50%, `make benchmark`
  +0.21%. fsd 82,482 to 87,354 trytes (5 pages, 1,219 below a sixth),
  deepest stack 9,570 to 9,681. In the lookups fsd joins limbs twice as
  often as at the base (+453,906 steps), which other savings mostly
  offset; removing the joins is detrytus#112's.
- **Left for later:** fsd's own migration (the rest of #208). fsd's
  `sys::trytes` builds each `Tryte` with `Tryte::new`, whose range
  check stays in the code behind the opaque `tex` (0.31% of lookups);
  an unchecked constructor in trynum would remove it.
