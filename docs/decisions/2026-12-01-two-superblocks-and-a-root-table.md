# 2026-12-01 · Two superblocks and a root table

The first of the filesystem robustness pull requests: the last commit
should survive one damaged block (docs/filesystem.md, The superblocks).
Format 4 has two superblocks written in turn, a root table in each with
one live entry, and each inner node recording its children's sums. The
choices, and what was turned down:

- **The commit orders the writes, not the store.** Each store used to
  write block 0 last in its flush. With two superblocks a store would
  have to know which block is this commit's, so `Fs::commit` seals,
  flushes the tree, writes the superblock and flushes again, in one
  place; the file server's flush lost its block 0 case.
- **The hold is rebuilt at mount, not kept in memory only.** Freed
  blocks stay in use one commit longer, so the older superblock's tree
  is whole when a mount falls back to it. The spec's second freed set,
  in memory alone, would be empty after a reboot, and the first call
  after it could write over that tree. The mount walks the older tree
  past every block the mounted one shares (copy-on-write makes those
  the same nodes), so it visits only the nodes that differ, and holds
  the blocks the older boot record alone names.
- **The boot record is in both superblocks, not block 0 only.** The boot
  ROM reads block 0, but a mount from block 1 must still know the
  kernel's blocks, or it hands them out. `Fs` keeps the record it mounted
  with and writes it into every superblock, so a damaged block 0 mounts
  from block 1 and the next commit, to block 0, makes the disk boot
  again; until then `check` says it may not.
- **The sum covers the whole table, not the entries in use.** A mount
  refuses a superblock holding an entry of a kind it does not know, and
  that scan reads all `ROOT_MAX` entries; only a sum over them lets it
  trust an unused entry's zero kind. Summing `SB_WORDS` words (2,362 in
  this version) is a few thousand steps in the assembly loop per commit
  and per mount.
- **An unknown kind refuses the mount, with no fallback.** A newer
  version wrote it; falling back to the older superblock and committing
  would write over what that version meant. `E_NOFS`, as for another
  `FS_VERSION`.
- **A torn superblock write is ruled by outcome, not by length.** The
  plan expected a damaged block at fixed tear lengths, but a torn block
  keeps the rest of the commit before last, so a short tear leaves that
  commit sound and a long one may complete the new one. The test tears
  every length up to the end of entry 0 in nine operations and asserts
  each gives exactly the state before or after, never a mixture
  (`every_torn_superblock_length_is_before_or_after`).
- **The live root is compared with `RT_SUM` after the mount too.**
  Review found that reads after the mount went through the root with
  no sum to compare, and that a commit keeping the root recorded the sum
  read from its block, so a lost write of the root would have become
  permanent and invisible. Descents now start from the recorded sum, and
  an unchanged root keeps it.
- **Accepted limits.** A fresh node written early to free a window, and
  then lost by the disk, is never compared: its sum is filled in at the
  commit from what comes back. That needs a call changing more nodes
  than the server has windows (`NWIN`) and emptying none, so a tree of
  three levels: the test that reaches the early write
  (`tests/test_files_windows.py`) needed 26,000 directories in each of
  two, every name `NAME_MAX` − 1 code points long (measured 2026-12-01:
  14,000 each was not enough). The hold walk does not compare sums on
  the blocks it shares with the mounted tree, whose own walk compared
  them. A root that `delete` gave way to is sealed from the sum it
  loaded with, compared with its parent's record when it took over. A
  commit needed one more free block, since what it frees is held, so on
  a disk within about two blocks of full the first read of a file just
  written failed with `E_NOSPC`: its access-time commit copies the leaf
  while the old one is held. Resolved by a block reserve and a
  best-effort access time (2026-12-01, "A full disk stops writes, not
  reads").
- **The file server takes five pages.** Its image crossed four pages'
  68,890 trytes at the two superblocks (69,870), and the plan said not
  to shrink unrelated code to dodge it, so `FS_PAGES`, which
  `user/fsd.s` works out, became 5, two more pages of RAM. Measured
  2026-12-01: the image 66,864 trytes before the branch, 73,344 after it
  and the umask work it was rebased on (88,573 fit five pages); the
  stack 8,529 before, 8,553 after, of 9,597; the state in its heap one
  bit set larger (+2,472), 65,784 with the umasks.
- **The benchmark cannot show this.** `make benchmark` (about 616M
  steps) moves by about 16M between the pipe server's scheduling modes
  on every build, so the server's own ticks from `ps` were measured
  instead, with a fixed seed and clock. The child sums, with the live
  root compared after the mount, cost about +329,000 per `wc` of the
  benchmark's words file (1.4% of the run: the benchmark's clock makes
  every read due an access time, so each `wc` commits about 860 times (until P1, 2026-12-02),
  each paying the seal's fixed cost), about +61,000 per `ls -l /bin`
  (1.7%: one sum read and compare per level), and about +18,200 at the
  mount's walk. Those add Task 7's two rounds, both measured 2026-12-01:
  the child sums (+309,000, +52,000, +16,476) and the live-root
  comparison (+20,000, +9,000, +1,744). The hold, measured 2026-12-01
  in Task 8, costs +8,161 at a mount whose older tree differs by one
  node and +3,408 over a session of writes. Tasks 8 to 12 did not
  measure `wc` and `ls` again, so the later changes' share of them is
  unmeasured.
