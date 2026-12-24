# 2026-12-03 · The file server copies by words at any alignment

The file server's `fs$memcpy` and `fs$memmove` moved whole words only
when dst and src sat alike on the 3-tryte words, and `memmove` copied
backward a tryte at a time whatever the alignment. Rust lays data out 8
trytes to a unit, and 8 is 2 more than a multiple of 3, so whether a
copy's two ends sit alike is close to a coin toss, and it flips with a
frame's size, a field's order, the inode cache's slot (136 trytes a
slot) or the heap's start. An investigation at 71ffdff found 19% of
fsd's user steps in these copies, 89% of them a tryte at a time, and a
misaligned inode copy (128 trytes) at about 2.8 times an aligned one,
so unrelated changes moved the read path's figures by hundreds of steps
a copy (filesystem.md, Small files, says the same of the place cache).

Now every copy goes by words. Trytes go one at a time until dst is at
a word's first tryte, then a whole dst word at a time, then the last
few. Where src sits alike a dst word is a src word; where not, its
three trytes are in two src words, `lo` below and `hi` above, and the
word is `(lo >> k) + (hi << (27 - k))`, k 9 or 18 trits: the two parts
share no trit, so the sum is exact. Two dst words a turn, so that the
word read as one's `hi` is the next one's `lo` without a move. A
`memmove` with dst above src does the mirror image from the end down.
The routines are in `user/fs_copy.s`, which `user/fsd.s` includes, so
that a test can assemble them alone; `tools/server.py` reads it with
the others for `ASM_LEAF` (they take no frame, so it stays 3).

Why no tryte is lost or invented: stores are whole dst words inside
`[dst, dst + n)` and single trytes outside them, so nothing past either
end is written. Every src word read holds a tryte the dst word being
built needs, so a read passes the source's ends by at most two trytes
and never reaches a page the source does not touch (a word never
straddles a page). The copy runs in the direction that reads each src
tryte before any store reaches it, and a word held over from one turn
to the next was read before the stores since, so an overlap either way
gives what a copy through a temporary gives. The remainders are `remr`'s
(-1, 0 or +1 for either sign); `rem`'s takes a negative address's sign,
and the kernel's addresses are negative, although the server's are not.

- **Tested on the bare machine** (`tests/test_fsd_copy.py`), not under
  the kernel, because a process's addresses are all positive: each
  program makes its own page tables, maps its data at positive or at
  negative virtual addresses, and runs the cases in ring 0, translated
  as the server is. The cases are the prototype's exhaustive set
  (memcpy at dst and src offsets 0 to 5, memmove at src offsets 6 to 11
  and overlaps -6 to +7, each at lengths 0 to 31, 40, 59 to 61, 120, 128
  and 184): 4,680 at each base, every tryte of each region, guards
  included, compared with a copy through a temporary worked out in
  Python. A source alone at either edge of a page whose neighbours are
  not mapped, at each of a word's three trytes, shows the reads keep to
  its words: a read past them faults. A third test holds the cost of a
  misaligned copy and of a backward one within 1.5 times an aligned
  forward copy. They run at one hart count only: the other harts
  start stopped, so a second run would repeat the first. `FS_COPY`
  names another routines file to run them on (and warns that it does).
- **Seen to fail.** The model test passed on the old routines and the
  step test failed on them (780 against 282 steps). Of the prototype's
  broken variants, a `tins` 8 trits wide failed 144 cases and both edge
  runs, a backward `shi` by -17 failed 72 cases and both edge runs, and
  a word loop that stops one word early (`bgt` for `bge`) passed, as it
  should: the tail copies that word a tryte at a time, the same trytes.
  On the new routines, an end one tryte late, a left shift of 17, a
  forward copy for an overlap upward and a backward pair loop that runs
  one word low each fail the model test; an extra read of the word past
  `hi` fails only the edge test, and `rem` for `remr` fails the model
  test only at the negative base (at positive addresses it lands on the
  right word by luck, reading one it should not, which the edge test
  catches).
- **Rejected:** the prototype's four misaligned loops (`shi` and `tins`
  per case and direction, one word a turn), 1.55 times the aligned cost
  for an inode and twice the code; unrolling the aligned loop as well,
  which would make aligned copies cheaper but widen the spread this is
  for; aligning Rust's data to 3 trytes, which `repr(align)` cannot do
  (powers of 2 only).

**Measured**, 2026-12-03, against f3fd50f in a worktree of its own.
The routine's steps (the test's `instret` around the call):

| copy | before | now |
|---|---|---|
| 128 trytes, alike | 282 | 240 |
| 128 trytes, not alike | 780 | 314 |
| 1,500 trytes forward, alike | 3,018 | 2,518 |
| 1,500 trytes forward, not alike | 9,012 | 3,279 |
| 1,500 trytes backward, alike | 9,008 | 2,518 |
| 1,500 trytes backward, not alike | 9,008 | 3,294 |

fsd's user ticks from `ps` per command, (n = 25 less n = 5) / 20, one
hart, seed 1958, the clock at 2027-01-01, a 243-block disk: a later
`cat` of a 2,500-tryte file in blocks 96,040 to 82,361 (-14%), of a
243-tryte inline file 27,278 to 22,979 (-16%), and `echo 123456789 >>`
the block file 199,908 to 186,340 (-7%). Steps, step limit lifted, one
hart: `cp`'s test 10,225,332 to 9,907,709 (budget 25M), redirected files
17,909,230 to 17,634,784 (20M), the daemons 8,596,311 to 8,471,766
(10M), two writers 9,095,719 to 8,864,417 (20M). `make benchmark`
588,147,458 to 585,830,035 steps, which also moves with how the pipe's
processes are scheduled. The server's image 92,859 to 93,075 trytes,
still 6 pages; its deepest chain 9,504 of 29,520 both.

- **Not here.** `memset` goes by words already; `ll$ld4` and `ll$st4`
  cost as much as the copies did, from a byte a tryte, not alignment;
  the kernel's `copyin` and `copyout` (`kernel/rt.s`) still go by words
  only when both ends start a word, and would take the same change.

**Second step: the cached inode is lent, not copied out.** Three of the
four copies of a cached read were `iget` handing out the inode (128
trytes) to code that read a field or two of it, and the fourth was
`atime_due` doing the same inside `Server::accessed`. `Fs::with_inode(ino,
f)` (`ops.rs`) gives `f` a `&Inode` into the cache's slot: on a hit no
copy, on a miss the record is read in as `iget` does (`read_inode`, kept
out of line so that the generic part is small and the reads that hit
carry no Item), same errors. `iget` is now `with_inode(ino, |n| *n)`,
for what changes an inode and puts it back. Used by `read_at` and
`goes` (the size and type), `atime_due` and `accessed` (the times),
and the file server's `read` (type, size), `write` (the size, for the
append position; the inode it changes is read again after `write_at`,
as before) and `lseek` to the end. The paths that pass an inode on
(`lookup`, `walk_path_with`, `writable`, `stat`) still copy, as the
callee takes `&Inode` and `&mut self` together.

Why it never lends a stale or half-written inode: the slot is what
the cache holds, and every change to the tree drops it (`forget_for`,
at the start of each put, delete and split) or replaces it (`iput`,
after the put), an abort drops them all, so what is lent is what an
`iget` would copy. `f` gets the record alone while `self` is borrowed
for the call, so it can change nothing, and it cannot keep the
reference. Tests (`lib/rust/tryfs/src/tests.rs`): the lend equals
the tree's own record, decoded, for a file, a directory and the root,
warm and after a mount (not `iget`, which lends through it), and a missing
inode gives E_IO without running `f`; after an `iput` of a new size
and mode, before and after a commit and a mount, the lend shows them;
after an abort it shows the committed record, not the put; and the
reference lent is the cache's own slot, on a hit and after a miss over
a cache of 4 with 6 files (seen to fail on a `with_inode` that copies
`iget`'s result). Counting copies is not possible in the crate's tests,
so that last test is the pointer check, and the step counts below are
the measure of the read path.

Test hygiene from Task 1's review, in `tests/test_fsd_copy.py`: the
module overrides the `harts` fixture with one that is not parametrised,
so the 3-hart duplicates are not collected (159 tests, where the
suite's skip count had 159 more); `FS_COPY` set in the environment now
warns, naming the file the tests run; the step test bounds the backward
copy with src 6 trytes into a word and dst 4 above it (not alike, 3,294
steps, 1.31 times the aligned forward copy's 2,518) as well as dst 3
above (alike).

**Measured again**, 2026-12-03, the same five figures and the same
method, against 1c78037 (the first step; one figure, the block read at
n = 5, 1,455,336, reproduced in a worktree of its own to check the
harness) and f3fd50f:

| fsd ticks per command | f3fd50f | 1c78037 | now |
|---|---|---|---|
| `cat` of 2,500 trytes in blocks, cached | 96,040 | 82,361 | 68,262 |
| `cat` of 243 trytes inline, repeat | 27,278 | 22,979 | 21,629 |
| `echo 123456789 >>` the block file | 199,908 | 186,340 | 185,445 |

| steps, limit lifted, one hart | budget | f3fd50f | 1c78037 | now |
|---|---|---|---|---|
| `cp`'s test | 25M | 10,225,332 | 9,907,709 | 9,903,163 |
| `cp` over a longer file | 25M | 4,152,457 | 4,104,618 | 4,101,867 |
| redirected files | 20M | 17,909,230 | 17,634,784 | 17,593,771 |
| the daemons | 10M | 8,596,311 | 8,471,766 | 8,459,061 |
| two writers | 20M | 9,095,719 | 8,864,417 | 8,808,073 |

`make benchmark`: 588,147,458, then 585,830,035, now 584,097,024 steps
(it moves with pipe scheduling as well). The server's image 93,075 to
93,730 trytes (each use of `with_inode` is an instance of the generic
function; 6 pages, room 118,098); its deepest chain 9,504 of 29,520,
unchanged.
