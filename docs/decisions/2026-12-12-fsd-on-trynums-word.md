# 2026-12-12 · fsd on trynum's Word (#222, PR 2)

PR 2 of 3 moves the file server onto trynum, with the additions PR 1
made; ipd is PR 3. fsd's three files are at 0 `int-binary` and 0
`unsafe-no-safety` (from 167 and 16), and the baseline has no fsd entry.

- **Word from the call to the store.** Calls go through `trysys::call`
  over `&[Word]`; the call's words, positions, ids and errors are
  `Word`, and the store's edge converts nothing. The asm leaves
  (`fs_find.s`, `fs_sum.s`, `fs_copy.s`) are declared over `usize`,
  `Word` and `B32` and are unchanged. An address or an index is a
  `usize`: the compiler folds and hoists `usize` arithmetic, where
  `Word`'s builtins are opaque calls it cannot move out of a loop over a
  block's words. A caller's address moved by an offset wraps, as the
  machine's add does, to one the kernel refuses with E_FAULT.
- **Modes are `B32` at the inode's edge.** `bits`, `any` and `without`
  in `servers/fsd/src/lib.rs`. A word no `B32` holds (negative, or past
  32 bits, which only damage on the disk makes) has no bits: `without`
  leaves it as it is, and `may` grants no one but root anything. Root
  keeps what it has with no execute bit set: read and write, and search
  on a directory, through `may`'s `is_dir` test. The old code took the
  low 32 bits; no valid mode differs.
- **A counter that is not a number on the disk is a `usize`.** The
  windows' LRU clock as a `Word` sent `touch` out of line and raised the
  boot by 6% (measured); as a `usize`, as the `u32` it was, it costs what
  it did. The residency numbers stay `Word`, as `fs_find.s` compares them.
- **`sys::tryte` is unchecked twice**, `Tryte::from_i32_unchecked` of
  `to_i32().unwrap_unchecked()`: nine trits of `tex` fit by construction,
  and the checked form stays in the code because `tex` is opaque. A trace
  of 200 lookups, split by fsd's listing, put +75,361 steps in
  `sys::trytes` with the check, which doubled it.
- **No out-of-line core or trynum call over `Word`, no `Neg` call and no
  `ll$` division helper**, held by `tests/test_fsd_calls.py` on fsd's
  translation. `[Word]::contains` and `Range::contains` over words stayed
  calls, so fsd and tryfs spell them as loops and comparisons; spawn's
  block count divides words, one instruction, where two `ll$sdiv64`
  calls were.
- **`Store::copy_words` with one slot is a move.** fsd's `copy_words` used
  `copy_nonoverlapping` when both slots were one window and the ranges
  could overlap: undefined behaviour to Rust, though `fs_copy.s` copies
  through a temporary, so detrytus gave the right trytes and no test could
  see it there. It is `ptr::copy` now, and tryfs's default says the same
  case is a move (a tryfs test, seen red with the forward copy). On the
  host, rustc's debug precondition check aborts the old form.
- **Figures**, matched builds, seeds 1958, 2 and 3 identical: boot
  928,410 to 905,915 steps (-2.4%); `make benchmark` 163,425,096 to
  162,839,209 (-0.4%); `make fsbench` create 156,042,603 to 155,010,182
  (-0.7%), ls 152,997,887 to 149,106,594 (-2.5%), lookups 28,637,403 to
  28,203,834 (-1.5%); fsd 77,361 to 75,687 trytes, 12,886 short of a
  sixth page.
- **Word arithmetic on a disk value stops before it wraps.** As
  `i64`s, a sum or bound of two words could not leave the range; as
  words it wraps. Granny's review found `read` taking `size - pos` with
  a damaged size of `Word::MIN`: the count wrapped large, and `read_at`,
  which trusts its caller to stop at the size, handed over the rest of
  the leaf, another file's text. A read at or past the size now reads
  nothing before any subtraction. A sweep of every `Word` add, subtract
  and multiply in fsd found three more on disk values, each now bounded:
  lseek's offset bound from a negative end, stat's sum of extent lengths
  (E_IO past the disk's blocks) and statfs's inode count (saturating).
  The sweep missed one that a guard sat before but did not make
  wrap-free: spawn's block count, `(rest + PAGE - 1) / PAGE`, after a
  check that the header's size fits the file's. For a size near
  `Word::MAX` the sum wrapped, a slice panicked and fsd exited; it is
  `(rest - 1) / PAGE + 1` now (Granny's re-review). A second sweep for
  that pattern, a constant added after a one-sided bound, found no other.
  Stat's bound cannot be reached on a disk only fsd writes after mount:
  the mount refuses a malformed extent, one off the disk, or a block
  used twice, so a mounted file's lengths sum to no more than the disk
  has. A disk rewritten after mount is another matter (diskd takes
  writes from any caller, and a leaf's linear sum can be kept while
  `EX_LEN` changes), so the bound stays, and a test holds the mount's
  refusal of a malformed extent. `tests/test_files_damaged_size.py` writes
  the damage with sound sums, through the host tool's `size` and
  `extent-len` commands and a rewritten superblock.
- **readdir at `Word::MAX` is a new refusal.** A listing whose position
  is `Word::MAX` answers E_INVAL and gives no entry. The i64 code gave
  the entry and kept a position past a word, which a later lseek then
  refused; the `Word` code wrapped it to `Word::MIN`. This is neither:
  a call that worked before now fails, which only an lseek to the
  largest word can reach.
- **`make fsbench`** is #201's workloads, which #220 measured outside the
  tree: 2,000 creates, an `ls` of 2,000 names and 1,000 lookups, net of a
  boot, one hart, fixed seed and clock, no JIT (`tools/fsbench.py`).
