# 2026-12-01 · A full disk stops writes, not reads

Eelco hit it twice on the site's disk: a read of a file, and the start of
a program, each committed an access time and failed with `E_NOSPC` on a
full disk, so nothing could even be looked at; and `rm` needed a block
to free blocks, so the disk could not be emptied. Both come from the
copy-on-write rule that every change, deletes included, copies its path
before it frees anything. He decided on 2026-12-01 that a full disk
should stop writes and nothing else.

- **A reserve of free blocks that ordinary allocations leave alone.**
  `Fs::reserve` is `min(RESERVE_BLOCKS, blocks / RESERVE_SHARE)`, 27 and
  27 (`include/layout.s` has the comment). Once only the reserve is
  free, a data or node allocation fails with `E_NOSPC`, and the calls
  that free space may take it: `unlink`, `rmdir`, `open` with `O_TRUNC`
  of a non-empty file, a `rename` that replaces a file, and the access
  time. Sizing: the worst such call is the replacing rename, 7 records
  (both directories' inodes and entries, the replaced inode and its
  extents, the moved inode) with the extents over 2 leaves, so 8
  leaves' paths. At four levels that is 8 x 3 + the shared root = 25
  blocks, rounded up to 3^3 = 27; five levels need far more churn than
  a disk's life gives. Measured 2026-12-02 by a test that re-runs it,
  `every_call_that_frees_space_fits_the_reserve_on_a_three_level_tree`
  in `lib/rust/tryfs/src/reserve_tests.rs`, which asserts each peak is
  at most `RESERVE_BLOCKS` and prints them with `--nocapture`. A peak is
  the fewest free blocks the call succeeds with, every other free block
  taken: what its copies allocate before the commit gives back what it
  frees. Re-measured on format 5 (2026-12-02), on 7,000 blocks (the
  full reserve) and a three-level tree of
  59-code-point names in two directories: a rename replacing a file of
  1,000 one-block extents, which span two leaves, from the other
  directory 9, and one replacing a file of 400 full extents (12 blocks
  each), which span 3 leaves, 9; an unlink of an empty file 6, of a file
  of 400 one-block extents 6, of the 400 full extents 6; rmdir 5; a
  truncation of the 1,000-extent file 4 and of the full-extent one 4; an
  access time 3. The format 4 figures were the same but for the
  400-extent unlink, 5 then, but they were taken on a smaller disk (2,187
  blocks) without the full-extent file, so the comparison is not like
  for like.
  A third leaf of extents did not raise the
  worst call. The first measurement, 2026-12-01, was in a scratch
  copy that was not kept, so nothing could re-run it; the final review
  found that, and its figures are dropped rather than carried. The
  review's own probe used files of 400 extents, which fit one leaf then
  (6,552 words at 7 an extent), so it never met the two-leaf case.
- **The cap, and why the minimum disk keeps none.** A disk gives up at
  most a 27th of itself: 243 blocks keep 9, a two-level tree's worst
  call (8 leaves and the root); below 27 blocks it keeps none, so the
  3-block minimum fills to its last block. The share is a u32
  division, the machine's own, so `statfs` and the host tool agree with
  the server.
- **The flag is scoped per operation, not per call.** The server does
  not open the reserve for a whole call, because one transaction can
  free and then write: the host's `put` truncates a file and then
  writes its new data, and with the flag open for the call that data
  would take the reserve instead of stopping at it. So `with_reserve`
  wraps only the freeing operation inside the crate (`unlink`, `rmdir`,
  a replacing `rename`, `truncate`, `accessed`), puts the flag back as
  it was whether the operation worked or not, and so nests. A replacing
  rename writes its entry over the old one rather than deleting and
  putting `to`: a put into an emptied leaf could land in a full
  neighbour and split, which the sizing above does not allow.
- **Access times are best effort, in the crate.** `Fs::accessed` may
  take the reserve, and when it finds no block the update is skipped and
  the read is served with the old time, as Linux does. As first built,
  only a lone `E_NOSPC` was skipped, and `E_IO` still failed the read;
  since 2026-12-02 ("Answers that tell the truth") any failure drops the
  time, in `Fs::note_read`, which the server's `read` and `spawn` reach
  through `Server::accessed`. A related change (P1, approved 2026-12-02): an
  access time is not written when `now` is not past the file's
  modification and change times, since the file would still be due and
  every read would write one; one predicate, `past_changes`, decides
  both whether a file is due and whether the new time ends it. Under
  the benchmark's clock, which makes every read due, that cut the
  commits of `make benchmark` from 1,314 to 1,002 and its steps from
  630.0M to 588.0M (587,971,099), both without `ps` (with `ps`: 1,317
  and 1,002 commits).
- **The release commit.** Without more, a full disk still could not be
  emptied: a delete holds its old path and the file's data until the
  next commit, and the hold, not the data, fills the disk. After a
  commit that holds more than is free beyond the reserve (free <
  reserve + held), a commit of nothing follows (since 2026-12-02 written
  by the next changing call, `Fs::settle`: "Answers that tell the truth"), so
  both superblocks name the tree and nothing is held, and the freed
  blocks are free for the next call. The condition is not `free <=
  reserve`: a full disk settles with the reserve plus the last commit's
  old path free and as many held, so that would never be true after a
  commit. A fill (held equal to what is free beyond the reserve) and a
  commit freeing less than that do not fire it, and keep the fallback.
- **`statfs` is `f_bavail`.** `SF_BFREE` is the free blocks less the
  reserve, floored at 0, held blocks not among them, and `SF_IFREE` is
  worked from that. `bin/df`'s Used is `SF_BLOCKS` less `SF_BFREE`, so it
  counts the reserve, and its Free is the host tool's `info` `free`,
  less `held`, less `reserve`, floored at 0. `info` gains `reserve`, and
  the host tool's `boot` says `E_NOSPC` rather than `E_IO` when the
  reserve refuses a block of the run it found.
- **A refused commit forgets its call, in the crate and in the
  server.** Found in the final review (2026-12-02); older than the
  branch, which brought it to light. `write_commit` on a refused write
  put back only the live root and marked the filesystem unmounted, and
  the file server, which commits after every call that returns Ok, did
  nothing more on a commit error. lseek with `SEEK_SET` or `SEEK_CUR`
  returns Ok without mounting again, so its commit sealed the refused
  call's fresh blocks, which held nothing it had written and older
  sealed nodes on the disk, and named that tree in a new superblock over
  the fallback: files lost, the inode count wrong. Now `write_commit`'s
  failure arm calls `Fs::abort` after restoring the live root, and
  `Server::serve` also aborts on a commit error, so the all-or-nothing
  does not rest on the crate alone. Abort restores `root`, `next_ino`,
  `inodes` and `boot` from the committed state and empties `fresh` and
  `freed`, so `changed()` is false after it by construction, and any
  later commit before a mount writes nothing. A refused release has
  nothing to forget (its commit had none fresh or freed) and keeps its
  hold, which the older superblock still names. Tests:
  `a_commit_after_a_refused_one_writes_nothing` (red before the fix) and
  `a_commit_after_a_refused_release_writes_nothing`, in `power.rs`.
  The server's arm had no runnable check then, since no test disk
  refused writes; `tests/test_files_refused.py` (2026-12-02) makes one.
- **No `FS_VERSION` bump and no `FS_PROTOCOL` bump.** The reserve is
  policy, not format: a disk made before it mounts, and is read and
  refused writes by the same rule. One already filled into the reserve
  (free at or below it) reads, refuses every write and create with
  `E_NOSPC`, and can free space only while its free blocks cover the
  copies of the deleting call (a probe with 2 free blocks and a
  three-level tree could not unlink its big file). Such a disk is
  rebuilt: its files are read off and put on a new disk, as for a format
  change (nothing carries over, 2026-12-01). No commit leaves free at or
  below the reserve in memory, but a disk made with the reserve can come
  up there after power is lost between a delete's commit and its release
  commit, since the mount holds what the delete freed while the older
  superblock names it. Its first commit frees that hold (since
  2026-12-02 its first changing call, which settles first), so any call
  that may take the reserve (an `rm` of another file, a read whose
  access time is due) recovers it; an ordinary write is refused until
  then. `a_cut_before_a_release_comes_up_at_the_reserve_and_recovers`
  (`power.rs`) cuts there for each of 40 files of a full 243-block disk:
  18 came up at the reserve exactly, and all 40 recovered (2026-12-02,
  found in the final review). That holds for deletes: a cut before a
  replacing rename's release came up one block below the reserve in the
  reviewer's probe, all 40 recovered, and recovery from there is not
  measured beyond it; a disk that does not recover is rebuilt. An old
  client reading `SF_BFREE` sees less free space, never a wrong
  register.
- **Measured, 2026-12-01 and 2026-12-02.** The file server's image, in
  trytes: 74,238 at the branch's start (Task 0) and 77,055 at 43d861a,
  of 88,573 for five pages. Its stack, in trytes: 8,553 and 9,096, of
  9,597, which leaves 501 spare (it was 1,044), so the next addition to
  the server may meet the build's stack check. The smallest disk `make`
  builds went from 132 to 137 blocks (1c3822d against
  1b3e185). It is 144 at 7c230dc, main before the format 5 branch, and
  144 on format 5, so format 5 did not move it (2026-12-02, building
  with 137 to 144: 143 fails and 144 builds at both); the 7 blocks came
  with other changes on main, not bisected. Two tests that fill a disk
  close to full, `tests/test_ssh.py` and `tests/test_text_tools.py`,
  needed 120 and then 128 blocks, and any like them needs the reserve in
  its arithmetic.
  What the guards cost a write, in fsd ticks from `ps`, measured
  2026-12-02: 1 hart, seed 1958, the clock at 2027-01-01, `cp` of a
  243-tryte file n times, per write (n = 25 less n = 5) / 20. At 243
  and 6,561 blocks: 414,641 and 445,646 before the branch (1c3822d);
  423,368 and 470,786 at 43d861a, and the same at 8a8749f, because the
  release check walked the held set on every commit and a hold spans
  the disk (nodes at its end, data at its start), so the cost grew with
  the disk; 415,990 and 442,061 once `Bits` keeps a count of its set
  bits (70e50b9), +1,349 and -3,585 against 1c3822d. The second is
  below the base, probably because `remove_all` and `add_all` now skip
  the words where nothing changes (not isolated by measurement). The
  guard, `statfs` and the release read that one count,
  `Fs::free_blocks`, so they cannot disagree on what is free, and none
  of them walks the bitmap, full disk or not.
- **Accepted limits.**
  - The release fires on any commit that holds more than is free beyond
    the reserve, so after any delete bigger than the free space beyond
    it, not only near full. The cost: until the next commit, the older
    superblock names the same tree as the newer, so a damaged newest
    tree has no older one to fall back to. Eelco chose on 2026-12-02 to
    keep it as it is. Turned down: freeing the hold in the middle of the
    call by writing a superblock of the last commit, which is more code
    in the hot path for the same loss.
  - A tree past four levels (churn, since `delete` never merges) could
    make a freeing call need more than 27 blocks; it then fails cleanly
    with `E_NOSPC`, aborted, and the disk is as it was.
  - A disk below 243 blocks keeps less than a two-level tree's worst
    call: 8 leaves and the root, 9 blocks.
