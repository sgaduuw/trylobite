# 2026-12-02 · File data is copied on write and summed

Until format 5 a data block was written over where it lay, so a power cut
could leave a file with a half-new block under a tree that said nothing
had changed, and a block the disk damaged was found by nobody until a
program printed garbage. The tree already copied nodes and summed them;
the data now follows the same rules (docs/filesystem.md, File data).
`FS_VERSION` 5 with no converter, `FS_PROTOCOL` still 5: a disk of format
4 is rebuilt, its files read off and put on a new disk, as for earlier
changes of format.

- **An extent is `[start, len, birth, sum per block]`.** The sums have to
  live where the block's other facts do, the extent, so that one tree
  update records a block and its sum together. The birth is the
  commit the extent's first block was written in; it is there for the
  freeing rule of the snapshot work (PR 4, not built), which must never
  take a block for older than it is. A block added to an extent keeps its
  birth, so it may look older, never younger. Mount refuses a birth after
  the commit that wrote the leaf (one predicate, `extent_ok`, for mount
  and for the checker).
- **At most `EXT_MAX` (12) blocks an extent.** The value is then
  `EX_SUMS + 12` = 15 words, `tree::Item`'s size, and that lives on the
  file server's stack, which has 372 trytes spare (9,225 of 9,597 at
  83,745 trytes of image, measured 2026-12-02). A longer extent would
  have needed the stack or a second kind of item. A file written from the
  start has one extent every 12 blocks; a compile-time assert pins the
  sizes together.
- **A write copies a committed block, and nothing else is written over.**
  The copy is the point: the old data stays under the old tree until the
  commit. The old block is checked against its sum first, unless the
  write covers the whole block, because copying bad data would give it a
  good sum. The block is filled and summed before the tree changes, so
  one update of the extent carries the sum (before, a second walk, a seek
  and a put, did that). A block made fresh in the same call is written in
  place, since nothing points to it.
- **A read sums a block once per window load, not per call.** The window
  remembers it checked the slot (`Store::checked`); a block already in a
  window and good costs no lookup while its extent is cached (the
  4-entry `ecache`). A failure is `E_IO`, and the server
  names the disk block on the console (`fsd: bad sum in block N`), reset
  after every call so a stale one is never named later. A program load
  sums each block of the program once a load; `spawn` checks the first
  before it believes the header's size and magic.
- **A loader may abandon the child it is loading.** `loadw(pid,
  LOADW_ABANDON)`. A damaged block fails the sum but stays unchecked, so
  each retry of a spawn whose second lot was bad made another child that
  waited for blocks that would never come, until spawns answered
  `E_NOMEM`; found in review, and the test
  `test_a_damaged_long_program_leaves_no_half_loaded_child` was red
  without the kernel call and again without the server's use of it. The
  kernel ends it as killed, as when its loader exits, but as nobody's
  child: the server answers the spawn's caller `E_IO`, never the child's
  number, so the caller could not wait for it, and while it stayed the
  caller's child it was a zombie holding one of the `NPROC` slots until
  the caller ended, one for each failed spawn of a shell or a daemon
  (found in the whole-branch review;
  `test_an_abandoned_spawn_leaves_the_caller_no_child_it_cannot_name` was
  red without it). With no parent, `bury` frees the slot as soon as it
  ends, and `wait` on it is `E_NOCHILD` (docs/kernel.md, System calls). A
  loader that ends mid-load still leaves its children their parents, as
  before; the caller of a file server that ends mid-spawn is in the same
  position, and that case is left as it was. A spawn whose damaged
  extent follows a hole now answers `E_IO`, not `E_NOEXEC`.
- **`fs_sum` moved to `user/fs_sum.s`, at 5 steps a word (it was 7).**
  Summing a block is 6,561 words, so the loop is the cost of every
  load. It has a test of its own against the crate's sum on the machine
  (`tests/test_fs_sum.py`), including skipped words.
- **Mount judges an extent by its head.** It used to decode every sum of
  every extent to ask three things; `ExtentHead` reads the first words
  only, and `extent_ok` takes it, so the rule still lives in one place.

**What it costs**, measured 2026-12-02 against main (7c230dc, built in a
separate worktree), 1 hart, seed 1958, the clock at 2027-01-01. Ticks are
fsd's user ticks from `ps`, per command, (n = 25 less n = 5) / 20, the
disk of 243 or 6,561 blocks, a 243-tryte file `f` of `x`s:

| per command | 243, main | 243, now | 6,561, main | 6,561, now |
|---|---|---|---|---|
| `cp f g` onto an existing file | 422,563 | 455,156 | 448,628 | 481,221 |
| `echo 123456789 >> g` (committed block) | 132,356 | 189,294 | 132,356 | 215,359 |
| `echo 123456789` (no file; the load alone) | 31,026 | 42,424 | 31,026 | 42,424 |
| `cat f`, later reads (n = 25 less 5) | 25,708 | 25,637 | | |
| `cat` of an empty file, the same | 19,042 | 18,863 | | |

The first `cat f` after boot less the first `cat` of an empty file (two
runs): 87,759 on main, 115,490 now. Each command includes its program's
spawn, which is why the `echo` row is there: it is the cost of loading
`echo` (the load sums its blocks), and what is left of the append
without it is 101,330 on main and 146,870 and 172,935 now. The append
now grows with the disk, about 4 steps a disk block (184,630, 210,480
and 264,278 fsd steps at 243, 6,561 and 19,683 blocks, against 129,121
at each on main, measured 2026-12-02 at 055e1ed): each commit walks its
fresh, freed and held sets word by word from their lowest block to their
highest, and an overwrite now takes a data block near the start while
nodes come from the end, so the walks span the disk. Main pays the same
on any call that allocates a data block. A per-word summary in `Bits`
ends it, in its own change (Eelco, 2026-12-02), since a missing summary
bit could let a committed block be written in place ([A set walks only
the words it marks](2026-12-02-a-set-walks-only-the-words-it-marks.md)).
The "mostly the block's sum" of the first read is an inference, not a
measurement of the sum alone. Steps by `detrytus --stats`, 1 hart, of
each test's run with its step limit lifted by a scratch pytest plugin
(not in the repository): cp 24,025,103 on main, 28,017,092 now (budget
25M, raised to 31M with its measurement in the test); redirected files
18,049,340 and 19,652,201 (20M, which leaves 1.7%); daemons 8,602,347
and 9,526,607 (10M); two writers 10,515,129 and 16,569,465 (20M). `make
benchmark`: 589,287,301 steps on main, 585,713,925 now, the sorting
pipeline's count; its commits, read as the superblock's `SB_SEQ` before
and after the run on a copy of the disk, 1,002 on main and 763 now:
`tee` makes fewer, larger writes (75.7 trytes a write on main, 99.3
now), since the slower write lets more lines gather in the pipe between
its reads (an inference from the write sizes); every write still commits
and the sorted output is the same, byte for byte, so this count, and the
step count's drop with it, follows the write path's speed and measures
neither commit behaviour nor the read path (investigated 2026-12-02 at
055e1ed). The server's image: 77,199 trytes on main, 83,745 now, of
88,573; its stack 9,114 and 9,225 of 9,597. The reserve's worst call is
9 blocks of 27 now (`reserve_tests`, rerun 2026-12-02, with 400 full
extents over three leaves); the earlier figure it is compared with, also
9, is Task 5's and not rerun on main. The smallest disk `make` builds is
144 blocks on main and 144 now: format 5 did not move it (the 137 of [A
full disk stops writes, not
reads](2026-12-01-a-full-disk-stops-writes-not-reads.md) became 144 on
main before this branch; the cause of that is not bisected).

An investigation on 2026-12-02 found a write call at about 23.6k steps
on main (7c230dc) and about 98k with sums and copies (d8e636c), taken by
a step trace of the `cp` test at 1 hart, before the speed-ups of the
branch's later tasks. Its harness is not in the repository, and the
per-call figures were not remeasured after the speed-ups. `cp` writes
256-tryte chunks (`trystd` `io::CHUNK`), so a block of 19,683 trytes
takes about 77 write calls, each copying and summing the block. Raising
`CHUNK` would cut this for every writer and is a follow-up outside this
change.

- **Accepted limits.**
  - A write that copies a block pays the copy and the sum on every call,
    not once per block; large writes help by writing whole blocks, which
    skip the check and the read.
  - Mounting and `check` do not verify data blocks, so a damaged one is
    found at its first read, not at mount.
  - The birth is the commit of an extent's first block, so after growth
    it overstates the age of its later blocks.
  - Three tests sit close to their budgets: redirected files at 98%,
    daemons at 95% and cp at 90% of theirs, measured above.
