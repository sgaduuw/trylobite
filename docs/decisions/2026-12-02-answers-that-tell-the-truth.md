# 2026-12-02 · Answers that tell the truth

The full-disk work (#148) made a refused commit leave nothing behind on
the disk; the file server's answers still lied about what had happened
in three ways found in its review, and a fourth (readdir) found here. The rule now: a call that reports an
error did not happen, and one that happened reports success. What the
server keeps in memory follows the disk, not the call.

- **A write moves the position only once its commit lands.** `write`
  set `files[h].pos` before `serve` committed, so a refused commit
  answered `E_IO` and left the position past trytes that were never
  written. It now leaves the new position in `Server::moved`, which
  `serve` applies after `Fs::commit` returns Ok. `read` keeps setting
  its own: its reply no longer depends on a commit (below). `lseek`
  changes nothing on the disk.
- **A listing moves on only once the name is out.** `readdir` stored
  its cursor's key before copying the name to the caller, so a listing
  that answered `E_FAULT` skipped that entry at the next call. Same
  class, no disk involved.
- **An access time never fails a read.** A read copied its trytes out,
  then updated the access time, then `serve` committed, so a disk that
  refused the commit, or a damaged node on the way, turned a delivered
  read into `E_IO` (and moved the position anyway). `Fs::note_read` now
  makes the access time its own transaction: due, stamped with the time
  a closure gives (the server's clock call, made only then), committed;
  on any failure it aborts and the read answers its count. `accessed`
  lost its own skip of a lone `E_NOSPC`, so the one policy is in one
  place. It does nothing when the call has other changes: it commits on
  its own, so it must neither carry them to the disk nor throw them
  away (fsd's `read` and `spawn` have none). A refused commit leaves the
  filesystem to be mounted again, so the next call meets the disk's
  trouble rather than this read.
- **A call writes one commit: the release is the next call's.** After
  a delete bigger than the free space beyond the reserve, `Fs::commit`
  wrote the delete's commit and then the release commit; a refused
  release answered `E_IO` although the delete was on the disk, so an
  `rm` could report failure and have happened, and a retried `O_EXCL`
  create meet `EEXIST`. Ruling 13 of #148 had kept `E_IO` so the caller
  heard the disk was failing. Eelco ruled on 2026-12-02 that answers
  must be truthful at all times, and both choices then on offer broke
  that: `E_IO` lies about the delete, and Ok with the refusal swallowed
  hides a failed write from everyone. So the second write moved out of
  the call. `Fs::commit` writes one commit; `Fs::settle` writes the
  release, under the same condition (free < reserve + held), and fsd's
  `enter` calls it at the start of every call that is not read-only,
  before the call changes anything. A delete whose commit lands answers
  Ok; a refused release fails the next changing call, which has done
  nothing, so the disk's trouble is still told, to a call it is true
  for. Reads do not settle, so a full or failing disk still serves them.
  The purpose stands: the freed blocks are free before the next call
  needs one. A side effect: a disk that comes up held at the reserve
  after a cut before a release now recovers at its first changing call,
  an ordinary write included, not only at a call that may take the
  reserve. The host tool ends every change with `commit_both`, two
  commits, so it needs no settle. Tests: `power.rs`
  `a_delete_whose_commit_lands_is_ok_and_the_next_call_releases` (red
  before: the delete's call wrote two superblocks), seven release tests
  moved to settle, and `test_full_disk` (rm, then a write on the full
  disk) seen red with fsd's settle removed.
- **A disk that refuses writes, for tests.** `tests/test_files_refused.py`
  runs on a device smaller than the filesystem it holds (`--disk-blocks`,
  past the last block in use and short of the filesystem's last block):
  nodes come from the highest free block (`Fs::alloc_node`), which is
  past the device, so every commit fails, `E_IO`, while every block in
  use reads. The first such check of the server's refused-commit arm.
  Each test was seen red before the fix: the write's position 5 for 0,
  the read `E_IO` for its count, the listing `b` skipped.
- **Measured, 2026-12-02** (the stack by `tools/server.py`'s
  `stack_depth`, the image as `fs_end - V_USER`, the same script for
  both). At ac6ca89: image 77,343 of 88,573 trytes, stack 9,096 of
  9,597. With this change: image 77,199 and stack 9,114, 483 spare.
  Step counts of reads are not re-measured: the commits are the same
  ones, made inside `note_read` instead of `serve`.
