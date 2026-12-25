# The filesystem

A filesystem on detrytus' block device, shaped like a Unix one: files
and directories are inodes with permissions, an owner and four times,
directories hold names with `.` and `..`, and programs reach files by
path through descriptors, with `open`, `read`, `write`, `lseek`,
`readdir`, `stat` and `close`, and `unlink`, `rename`, `mkdir`,
`rmdir`, `utimes`, `chmod` and `chown`. Every record lives in one
copy-on-write B-tree, after bcachefs: a change never writes over what
the disk's tree points to, so the disk always holds the tree as the last
call left it.

The format is a Rust crate, `crates/tryfs`, which the host's disk tool
(`tools/rust/tryfs`, which `tools/fs.py` runs) builds on,
and its port to Tryst, `tryst/tryfs`, which the file server (`tryst/fsd`,
a process answering other processes' calls) and `sbin/fsck` run. The two are kept in
step by hand, the port's tests carried from the crate's
([tryfs in Tryst](decisions/2026-12-21-tryfs-in-tryst.md)).
Every number below is named in `include/layout.s`,
which both read too.

## Blocks

A block is one page, 19,683 trytes or 6,561 words. Memory is centred
(detrytus isa.md 5.2), so offsets are given from a block's centre, as
a program's block window sees them: trytes run
from −9,841 to 9,841 and words sit at −9,840, −9,837, ..., 9,840. A
word's low tryte comes first. The superblocks' words after the boot
record, and a node's, are numbered from the block's first word instead:
word `k` is at `BLOCK_W0 + 3k`.

Blocks 0 and 1 are the superblocks. Every other block is free, a node
of the tree, a file's data, or one of the kernel's (the boot record's).
Which blocks are free is not on the disk: mounting walks the tree and
marks every block it reaches, so there is no map to keep in step with
it, and no way for the two to disagree. A filesystem has 3 to
`FS_MAX_BLOCKS` (19,683) blocks, the two superblocks and a root leaf at
least; the disk may have more.

## The superblocks

There are `FS_SUPERS` (2) superblocks, blocks 0 and 1, written in turn:
commit `n` writes block `n & 1`, so the superblock of the commit before
stays whole on the disk while the next one is written, and a disk whose
newest superblock or tree is damaged still holds the commit before.

| Word | Name | Contents |
|------|------|----------|
| 0 | `FS_HEAD_MAGIC` | `FS_MAGIC`: a blank disk, all zeros, is not a filesystem |
| 1 | `FS_HEAD_VERSION` | `FS_VERSION`, 6 (1 was a flat directory and a FAT, 2 an inode table, 3 a B-tree with one superblock, 4 two superblocks and a root table, 5 data copied on write with each extent's birth and sums; 6 keeps small files inline) |
| 2 | `FS_HEAD_BLOCKS` | how many blocks the filesystem has |
| 3 | `FS_HEAD_BOOT` | `BOOT_MAGIC` (20,261,128) on a disk the kernel boots from, else 0 |
| 4 | `BOOT_FIRST` | the kernel's first block |
| 5 | `BOOT_COUNT` | how many blocks it has |
| 6 | `BOOT_PAGE` | the RAM page its first block loads into: 1 |
| 7 | `BOOT_ENTRY` | where it starts: `FW_BOOT`, the firmware, as the kernel's image names it |
| 9 | `SB_SEQ` | the commit that wrote this superblock, counting up: its parity is the block it is in |
| 10 | `SB_NEXT_INO` | the next inode number to hand out; numbers are not used again |
| 11 | `SB_INODES` | inodes in use |
| 12 | `SB_SUM` | the sum of words 0 to `SB_WORDS` − 1 (2,361), this word counted as 0 |
| 13 (`SB_TABLE`) | | the root table, below: `ROOT_MAX` (81) entries of `RT_WORDS` (29) words |

A sum runs over words from 0, `s = 2s + w` for each, kept within a
word (`FS_SUM_RADIX`). A node whose sum is wrong is damaged, and so is
a superblock.

The **root table** has an entry for each tree the filesystem holds.
Entries never move, so an index names one for good, and one not in use
is all zeros (`RT_NONE`). This version uses entry 0 alone, the live
filesystem; the room for more is the table's purpose (snapshots and
transactions, which later versions add as new kinds):

| Word | Name | Contents |
|------|------|----------|
| 0 | `RT_KIND` | `RT_NONE` (0), not in use, or `RT_LIVE` (1), the live filesystem |
| 1 | `RT_ROOT` | the tree's root node: entry 0's is word 14, `SB_ROOT` |
| 2 | `RT_SUM` | that node's sum (`N_SUM`), so a read of the root can tell it is the node written |
| 3 | `RT_ORIGIN` | the index of the entry it was made from: entry 0's own, 0 |
| 4 | `RT_BASE` | the commit it was made at: 0 for entry 0 |
| 5 | `RT_ATTACH` | the inode it is attached to: `ROOT_INO` for entry 0 |
| 6 | `RT_TIME` | when it was made, two words, seconds since 1970 and nanoseconds |
| 8 | `RT_OWNER` | who made it |
| 9 | `RT_NAME` | its name, `NAME_WORDS` words packed as a directory entry's name: none for entry 0 |

Mounting reads both superblocks. One is **sound** when its magic and
version are this format's, its sum is right, its `SB_SEQ`'s parity is
the block it is in (so two sound superblocks never share a commit, and
a copy in the wrong block is damaged), its filesystem has 3 to
`FS_MAX_BLOCKS` blocks, entry 0 is `RT_LIVE` with a root past the
superblocks and within the filesystem, and its boot record names blocks
of the filesystem past the superblocks. The mount takes the sound superblock
of the higher commit and walks its tree (The tree, below); if the tree
is damaged, it falls back to the other sound one and its tree. It
fails:

- with `E_NOFS` when neither superblock is of this format, having no
  `FS_MAGIC` or another `FS_VERSION`: a disk of format 3 is no
  filesystem, and nothing is written to it;
- with `E_NOFS` too, without falling back, when a superblock with a
  right sum holds an entry past entry 0 of a kind other than `RT_NONE`:
  a newer version wrote it, and reading half of its disk, or falling
  back to the older superblock and committing over the newer, could
  destroy what that version meant;
- with `E_IO` when a superblock is of this format but none is sound, or
  every sound one's tree is damaged.

Mounting writes nothing. The next commit writes the superblock the
mount did not take, so a damaged one is written whole again at the
first commit after the mount, and the disk has two again. A superblock
write cut off by a power failure, at any length, leaves the block
holding the commit before last, still sound, or the new commit whole,
or damaged, so the mount finds exactly the state before the commit or
the one after, never a mixture.

Words 3 to 8 are detrytus' **boot record** (detrytus
docs/platform.md, Booting from a disk): with no program, `detrytus run
--disk` loads blocks `BOOT_FIRST` to `BOOT_FIRST + BOOT_COUNT − 1` into
RAM pages from `BOOT_PAGE` and jumps to `BOOT_ENTRY`. `tools/fs.py new
--boot shell.s` and `tools/fs.py boot` put a build's pages 1 and up
(the kernel, the firmware and the built-in programs) in the first run
of free blocks long enough, never a superblock, and fill the record in,
its entry the image's own `FW_BOOT` (an image built with another
`NKCODE` boots where it was built to; one that names none, or an
entry outside the pages it loads, is refused).
The boot ROM reads block 0's record alone, but both superblocks carry
it: the filesystem keeps the record it mounted with and writes it into
every superblock it writes, and never allocates the kernel's blocks. So
a damaged block 0 mounts from block 1 with the kernel's blocks still in
use, and the next commit, which writes block 0, gives the boot ROM its
record back; until then the disk may not boot. Word 8 stays 0.

## The tree

A node is a block: a header, then items packed one after another in key
order.

| Word | Name | Contents |
|------|------|----------|
| 0 | | `NODE_MAGIC` |
| 1 | `N_LEVEL` | 0 for a leaf, one more than its children's above |
| 2 | `N_COUNT` | how many items it holds |
| 3 | `N_USED` | the words its items take |
| 4 | `N_SEQ` | the commit that wrote it |
| 5 | `N_SUM` | the sum of the header and items, this word counted as 0; its parent records it too |
| 9 (`N_ITEMS`) | | the first item |

An item is its key's length and its value's, in words (`IT_KLEN`,
`IT_VLEN`), then its key, then its value. A leaf's items are the
filesystem's records. An inner node's values are each a child of
`CHILD_WORDS` (2) words, its block (`CH_BLOCK`) and its sum (`CH_SUM`),
the child holding keys from that item's key up to the next item's; the
first covers every key below the second. A read that reaches a node
compares its sum with the one its parent records (for the root,
`RT_SUM`), so a write the disk lost, or put in another block, is found
as damage (`E_IO`) rather than read as the node it replaced. A new
node's sum is known only once its contents are final, so the commit
seals the new nodes children first, each parent recording its
children's sums and the superblock the root's (Transactions). A leaf
that would overflow splits in two by words, and the split goes up the
way to it; a root that splits gets a new root above it. A node left
empty is taken out of its parent, and a root with one child gives way
to it. There are no links between siblings, which copy-on-write would
have to keep up: the next leaf is found from the parent's next key. A
tree has at most 8 levels. Growth alone keeps one to three levels
on any disk this filesystem can have, but not every node need stay half
full: `delete` takes out an emptied node and never merges leaves, so
churn (many records made, most of them removed) can leave sparse inner
nodes and reach four levels on few live blocks. Eight is far more than
growth or churn reaches.

Keys compare word by word, a shorter key first when one is the start of
the other. Every key starts with an inode number and a kind, so each
inode's records sit together, its own record first:

| Key | Value |
|-----|-------|
| `[ino, K_INODE]` (−1) | the inode, `INODE_WORDS` (15) words, below |
| `[dir, K_DIRENT, name...]` (0) | an entry of directory `dir`: the inode it names (`DE_INO`) and that inode's type (`DE_TYPE`) |
| `[ino, K_EXTENT, end]` (1) | a run of the file's data: its first disk block (`EX_START`) and how many (`EX_LEN`, at most `EXT_MAX`, 12), for the file's blocks `end − EX_LEN` to `end − 1`, the commit its first block was written in (`EX_BIRTH`) and a sum for each block (`EX_SUMS` + i for block i) |
| `[ino, K_INLINE]` (2) | a small file's trytes in place of extents, `⌈size / 3⌉` words, three trytes to a word as a block holds them (Small files) |

An extent is keyed by its end so that the extent holding file block `b`
is the first whose key is after `[ino, K_EXTENT, b]`. A block of a file
no extent covers is a hole, and reads as zeros (`NO_BLOCK`, 0, is never
data). A file of `n` trytes has `⌈n / 19,683⌉` blocks at most, and the
rest of its last block is zero. Writing the block after an extent's
last grows the extent when the next disk block is free, so a file
written from the start has one extent per `EXT_MAX` blocks. The most
is 12 because `EX_SUMS + EXT_MAX` is the 15 words of the longest value,
which the file server holds on its stack. A block added to an extent
keeps the extent's birth, which never moves later, so the birth may be
older than the block it sits beside, never younger: the rule for freeing
blocks that goes by birth (not built yet, with snapshots under Later)
must never take a block for older than it is. A write into the middle
of an extent splits it, and each piece keeps the birth and the sums of
its blocks; mounting refuses an extent born after the commit that wrote
its leaf, or before commit 1.

## Inodes

| Word | Name | Contents |
|------|------|----------|
| 0 | `IN_TYPE` | `T_FILE` (1) or `T_DIR` (2) |
| 1 | `IN_MODE` | its permissions, Unix's bits up to 0o7777 (`MODE_MAX`): a new file's are what `open` asked for and a directory's what `mkdir` did, less the umask (0o644 and 0o755 under trystd's defaults of 0o666 and 0o777 and the 0o022 default umask; `MODE_FILE` and `MODE_DIR` are the host tool's) |
| 2 | `IN_UID` | its owner: the effective user id of the process whose call made it (root, 0, for the host tool) |
| 3 | `IN_GID` | its group: that process's effective group id |
| 4 | `IN_LINKS` | a file's names; a directory's 2 (its name and its `.`) and one for each subdirectory's `..` |
| 5 | `IN_SIZE` | a file's size in trytes; a directory's entries, `.` and `..` counted |
| 6 | `IN_ATIME` | when it was last read |
| 8 | `IN_MTIME` | when its contents last changed |
| 10 | `IN_CTIME` | when anything about it last changed |
| 12 | `IN_BTIME` | when it was made |
| 14 | `IN_PARENT` | a directory's parent (the root's is itself); 0 for a file |

A time is two words, seconds since 1970 and nanoseconds, from the
kernel's clock (`SYS_CLOCK`, kernel.md): the server reads it once per
call that may change something, so every time one call sets is the same.
Inode 0 is never used, so `NO_INO` (0) means none; inode 1 (`ROOT_INO`)
is the root directory, `/`.

Reading moves the access time only while it is no later than the
modification or change time, as Linux's `relatime` has it: so `ls -lu`
says whether a file was read since it last changed, and reading does
not write the disk every time. There is no other rule (Linux's 24 hours
has no counterpart here), so a file read once after each change has
its access time moved once. It moves only to a time past both changes:
with the clock not past the file's changes (`now` no later than either),
reading leaves it as it is, since the new time would still be due and
every read would write one. The time is best effort, and its own
transaction (`Fs::note_read`), committed before the read replies: when
anything stops it (no block even in the reserve, Transactions; a
damaged node; a disk that refuses the commit) the time is dropped, left
as it was, and the read still reports what it delivered. A refused
commit leaves the server to mount again at the next call, which meets
the disk's trouble. A program started from the disk (`spawnf`) has its
access time handled the same way.

## Directories

A directory's entries are its `K_DIRENT` items. A name of 1 to
`NAME_MAX` (60) code points packs into `NAME_WORDS` (20) words, three
code points to a word with the first the most significant, so names
sort as their code points do and a directory lists in that order. A
name holds no space, slash or control character, and is unique in its
directory. `.` and `..` are not stored: the server answers them from
the directory itself and its `IN_PARENT`, and they cannot be made,
removed or renamed. A directory takes no block of its own; its entries
share leaves with every other record, so a directory may hold as many
names as the disk has room for.

## Transactions

Every call that changes the filesystem is one transaction:

1. A node about to change is first copied to a free block, and its
   parent to point to the copy, and so up to the root; a node this call
   has already copied changes in place. Blocks the call allocates are
   *fresh*: nothing on the disk points to them. A data block follows
   the same rule (File data, below).
2. Blocks the call stops using (old nodes, a removed file's data) are
   *freed*, but stay in use until the commit, since the tree on the
   disk still points to them, and held one commit longer (below).
3. To commit, the server seals every new node, children before parents,
   so that each parent records its children's sums and the root table
   the root's; writes every block it changed and flushes them; then
   writes the superblock naming the new root, in the block the last
   commit did not write, and flushes again, so the superblock reaches
   the disk only once the tree it names is all there. Then the blocks
   the commit before freed are free, and those this one freed are
   *held* in their place.
4. A call that fails part way aborts: it forgets its changed blocks and
   gives back its fresh ones, and the disk still holds the last commit.
   A commit the disk refuses aborts the same way, in `Fs::commit` and
   again in the server, before the server mounts again: nothing of the
   call is left for a later commit to write.

So an answer tells the truth: a call that reports an error did not
happen, and one that happened reports success. A call writes at most
one commit (a full disk's release is the next call's, below), so
the disk cannot refuse a second write after the first landed. What the server keeps
in memory follows the disk, not the call: a write moves its file's
position once its commit lands, whether or not its caller is still
there to hear the answer, since its trytes are on the disk and the
next write must not land on them. A read, a seek and a listing
(`readdir`) change nothing on the disk, so what they did is their
answer: each moves the position (and a listing its place) only once
the reply has reached the caller. One that fails, such as a listing
whose name cannot be copied out, or whose caller ended before the
answer, leaves the open file where it was for the descriptor's other
holders. A read reports what it delivered whatever happens to its
access time (Inodes).

Freed blocks stay in use for one more commit, held, because the older
superblock still names the tree they are in, and a mount that falls
back to it needs that tree whole. The hold is not on the disk either:
mounting rebuilds it by walking the other sound superblock's tree past
every block the mounted tree uses (copied on write, such a block is the
same node with the same nodes under it), holding the rest, and holding
the blocks the older superblock's boot record alone names, since when
that superblock is block 0 the boot ROM still loads them. If that walk
finds the older tree damaged, the mount still succeeds, the older
superblock is marked as having a damaged tree, and what was held stays
held: holding too much is harmless. `statfs` counts held blocks as in
use, since none can be had before the next commit.

A **reserve** of free blocks is kept back from ordinary allocations, so
that a full disk can still be read and emptied: it is `min(RESERVE_BLOCKS,
blocks / RESERVE_SHARE)` blocks, with both constants 27 (`include/layout.s`
says how 27 was measured and why), so none below 27 blocks, 9 at 243 and
27 from 729. Once only the reserve is free, a call that needs a block
fails with `E_NOSPC`. Only the calls that free space may take it:
`unlink`, `rmdir`, `open` with `O_TRUNC` of a non-empty file, and a
`rename` that replaces a file, and the update of an access time, which
is best effort (Inodes). The rule is scoped to the operation that frees,
not to the whole call, so the write that follows a truncation (the host
tool's `put` truncates, then writes) takes ordinary blocks and is
refused at the reserve like any write. The host tool keeps the same rule.

What the reserve keeps costs disk. The smallest disk `make` builds grew
from 132 to 137 blocks (measured at 1b3e185 against 1c3822d, the commit
before the reserve). It is 144 at main's 7c230dc and 144 at format 5
(measured 2026-12-02 by building with each of 137 to 144: 143 fails and
144 builds at both), so copy-on-write data and sums did not move it; the
7 blocks between 1b3e185 (137) and 7c230dc came with other changes on
main (not bisected). Format 6 took it to 134 (measured 2026-12-02: 133
fails and 134 builds, against 143 and 144 at e227af2, main before it),
since its small files take no block (Small files). A test that fills a
disk close to full has the reserve in its arithmetic: the two that did
(`tests/test_ssh.py`, `tests/test_text_tools.py`) went from 120 to 128
blocks, each saying in its docstring what it needs.

A commit that holds more than is free beyond the reserve, which a delete
bigger than that free space always does, is followed by a commit of
nothing (the *release commit*, `Fs::settle`): the second superblock
names the same tree, so the older one names it too and nothing is held,
and the blocks the delete freed are free. The next call that may change
the filesystem writes it first, before it changes anything, rather than
the deleting call after its own commit: a call writes one commit, so its
answer says what happened (Transactions). A delete whose commit landed
answers success; a disk that refuses the release fails the next call,
which has done nothing. Calls that only read do not settle. The host
tool ends each change with two commits anyway (`Fs::commit_both`). Without it a full disk could not be
emptied: what `rm` frees would stay held until the next commit, and
the call that makes it needs free blocks to copy its path, which a full
disk has none of. The cost: until the next commit, the older
superblock names the same tree as the newer, so a damaged newest tree
has no older one to fall back to. A commit that holds no more than is
free beyond the reserve does not release, and keeps the fallback.

The reserve is policy, not format: a disk made before it mounts and is
read, and refused writes, by the same rule. One already filled into the
reserve (free at or below it) is rebuilt, its files read off and put on a
new disk, since it can free space only while its free blocks cover the
copies of the deleting call. No settled state leaves free at or below the
reserve in memory, but a disk made with the reserve can come up there
after power is lost between a delete's commit and its release commit:
the delete is on the disk, and the mount holds what it freed, since the
older superblock still names the tree that has it. Such a disk recovers
at its first call that may change it, which settles first and so frees
that hold, an ordinary write included; a read whose access time is due
recovers it too, since its commit frees the hold.
`a_cut_before_a_release_comes_up_at_the_reserve_and_recovers`
(`crates/tryfs/src/power.rs`) cuts there with each of 40 files of a
full 243-block disk as the one deleted: 18 came up with no more than the
reserve free (at it exactly, none below), and an `rm` then a write
worked after every one (2026-12-02). That was measured for deletes. A
cut before a replacing `rename`'s release came up one block below the
reserve in a review probe, and all 40 of those recovered too, but
recovery from below the reserve is not measured beyond that probe; a
disk that does not recover is rebuilt as above.

So the machine may power off at any time and the disk holds a whole
filesystem: the old one until the superblock is written, the new one
after. File data is no exception (File data, below): a committed data
block is never written over, and a new block is fresh like any other.
A new data block goes after the one before it in the file
if that is free, else the first free one from there on, else the first
from where the last search stopped (wrapping round), so files tend to
lie in runs. A node goes in the last free block instead: nodes gather
at the end of the disk and data at the start, so copying nodes at every
change does not leave free blocks scattered among a file's, and the free
space between stays in one run, where `tools/fs.py boot` can put a
kernel.

## File data

A write never writes over a committed data block. It copies the block
to a fresh one, writes the new trytes into the copy, takes the copy's
sum and records it, with the rest of the extent's change, in one update
of the extent, so a power cut leaves the old data under the old tree.
The old block is freed at the commit, like an old node. The old block is
read first, and its sum checked, unless the write covers the whole block
(then nothing of the old data is kept, and the copy starts from zeros).
A block this call already made is fresh, and a second write to it in
the same call goes in place. A write call changes at most one block,
since it stops at the end of the block the position is in, so each call
is one such copy.

A block's sum is a node's (`s = 2s + w`, above) over every one of its
6,561 words; it is kept in its extent (`EX_SUMS`), not in the block.
The file server checks it when it reads a block into a window, once for
each time the window is loaded, not for every `read` call: a block
already in a window and found good is not summed again. A block that
fails answers `E_IO`, and the server writes `fsd: bad sum in block N`
to the console, N being the disk block, so a damaged data block is
named as a damaged node is. A program load checks every block it hands
the kernel, and `spawn` checks the first before it believes the header;
a lot that fails abandons the child (Program files). The host tool's
`get` checks too. Mounting and `check` do not read data blocks, so a
data block that is wrong is found when it is read, not at mount. A
hole has no block and no sum.

These checks are not free. Measured on 2026-12-02 against main (7c230dc)
with one hart, in fsd ticks from `ps`, over 20 commands (25 less 5),
a write that copies costs more than one in place did:

| Per command | 243 blocks, main | 243 blocks, now | 6,561 blocks, main | 6,561 blocks, now |
|---|---|---|---|---|
| `cp` of a 243-tryte file onto a file | 422,563 | 455,156 | 448,628 | 481,221 |
| `echo` of 10 trytes appended to a committed block | 132,356 | 189,294 | 132,356 | 215,359 |
| `echo` with no file (a program load alone) | 31,026 | 42,424 | 31,026 | 42,424 |

The last row is what loading `echo` costs the server: it sums the
program's blocks, once for each load. Taking it off the append leaves
the data write: 101,330 on main and 146,870 now at 243 blocks, 172,935
at 6,561. These figures grew with the disk, about 4 steps a disk block:
each commit walked its fresh, freed and held block sets word by word
from their lowest block to their highest, and an overwrite takes a data
block near the start of the disk while nodes come from the end, so
those walks spanned the disk (main paid the same on any call that
allocates a data block, as the `cp` row shows). A set now marks the
words it may have bits in, one bit a word, and those marks one bit for
each 32 words, and its walks visit only the marked words. In fsd steps
from a trace, 1 hart, measured 2026-12-02: an append cost 184,630,
210,480 and 264,278 at 243, 6,561 and 19,683 blocks before (8803633),
and 186,039, 187,003 and 187,012 after. The first read of a 243-tryte file after boot
costs 27,731 ticks more than it did (115,490 against 87,759, less a
program that reads an empty file in the same run), mostly the block's
sum (not isolated), and a later read, once its window is loaded, 108
more (6,774 against 6,666, the same way). Write calls of `cp` are the
size of the chunk `io::copy` writes, then 256 trytes, so a block of
19,683 trytes took about 77 of them, each copying and summing the
block. The chunk is now 6,561 trytes, three calls a block (`COPY_CHUNK`
in `crates/trystd/src/io.rs`, which says why not a whole block, and in
`tryst/trystd/io.tst`): `cp`'s
test took 10,403,075 steps with it on 2026-12-02, one hart, and its
budget is 11.5M.

The step budgets of tests that write much had to follow. Counted by
`detrytus --stats` with one hart on 2026-12-02: `cp`'s test took
24,025,103 steps on main and 28,017,092 with the 256-tryte chunk (its
budget 25M, then 31M, now 11.5M as above),
the redirected-files test 18,049,340 and 19,652,201 (20M), the daemons
test 8,602,347 and 9,526,607 (10M) and the two-writers test 10,515,129
and 16,569,465 (20M).

## Small files

A regular file of at most `INLINE_MAX` (2,187, 3^7) trytes keeps them
in the tree, as the value of its `[ino, K_INLINE]` item, instead of in a
block of its own: `⌈size / 3⌉` words, word `k` holding trytes `3k` to
`3k + 2` in the order a data block's word `k` holds them. A file is
inline or has extents, never both. A write to a file with no extents
whose end stays within `INLINE_MAX` goes inline, the item sized to the
new end in place, grown with zeros, so a gap reads as zeros. Any other
write to an inline file first moves it to block 0, a fresh block with
its sum, and deletes the item, in the same transaction, so a power cut
leaves the file inline or in its block, never both or neither. A
truncation does not move it back: `O_TRUNC` deletes whichever the file
has, and the empty file's next small write goes inline again, as any
empty file's does. A directory has no inline data.

The leaf's own sum covers the value: damage to it is found as damage to
any node is, at mount or when the leaf is read, and the file has no sum
of its own. The value is read and written in place in its leaf
(`Fs::read_at`, `Fs::write_at`, the calls every reader and writer of a
file goes through, inline or not), never through a `tree::Item`, whose
15 words are on the file server's stack. 2,187 trytes keep an inline
item (2 header words, a 2-word key and 729 words) under an eighth of a
leaf, so a leaf holds at least eight; the aim is a web site's small
HTML, CSS and icon files. A program may be inline too: `spawn` copies
its value into a block window and checks the header there, so the
header has one path whatever holds it.

What it saves and costs, measured 2026-12-02 against main (e227af2,
built in a worktree of its own), one hart:

- **The disk.** A `make BLOCKS=243` disk has 71 files, 10 of them
  (14%) at most `INLINE_MAX`: every file of `/etc` and `/etc/svc.d`,
  `/bin/fail` and `/bin/spin` (the host tool's `ls`). It
  has 114 free blocks against 105: the 10 blocks those files took, less
  one more boot block for the kernel, which grew with the file server's
  sixth page. 100 files of 500 trytes take 5 blocks of a new 1,000-block
  filesystem, against 100 (the host tool, free blocks before and after).
- **The file server**, in fsd's ticks from `ps`, per command, over 20
  commands (25 less 5), a 243-block disk, seed 1958, the clock at
  2027-01-01:

| Per command | main | inline |
|---|---|---|
| `cp` of a 243-tryte file onto a 243-tryte file | 460,291 | 407,451 |
| `echo` of 10 trytes appended to a 243-tryte file | 190,713 | 159,992 |
| the same, to a 2,500-tryte file, in blocks on both | 190,696 | 197,899 |
| the same, to a 2,180-tryte file, which it moves to a block (a new file each command) | 255,877 | 393,522 |
| `echo` with no file (a program load alone) | 43,014 | 44,442 |
| `cat` of a 243-tryte file, later reads | 25,292 | 26,195 |
| `cat` of an empty file, later reads | 18,652 | 18,994 |
| `cat` of a 2,500-tryte file, in blocks on both, later reads | 94,532 | 104,905 |

The first `cat` of the 243-tryte file after boot, less the first `cat`
of an empty file (two runs), costs 87,952 inline against 114,717 on
main, with no data block to read and sum. A later read costs 7,201
against 6,640, each less the empty file's: the read remembers where it
found the value (`vcache`, the last few places, each with the tree's
generation, a count every change to the tree moves on; an abort, a
mount or a reset empties it), so a repeat read loads the value's
leaf alone, as a cached block's read loads its block, where finding the
value afresh is a lookup (11,729 without it, at 7f078eb). A place is
used only at the generation it was found at and only while the leaf's
slot is still checked; a leaf read again from the disk takes the lookup,
which also asks its parent whether it is the node written there. On main
the 2,180-tryte row appends into each file's committed block, which it
reads and sums first, as each command names another file; inline it is
the move, 137,645 more.

Neither path asks the tree more than it must. The inode's size, which
the caller has just read and so is cached, decides: a file past
`INLINE_MAX` cannot be inline, so `write_at` and `read_at` go to its
blocks with no lookup to ask, and a file within it is nearly always
inline, so `read_at` asks for its value first. Counted in loads (the
crate's tests, a store that counts them), a write to a file in blocks
costs what writing its block alone does, a first read of an inline file
what finding its value does, and a repeat read one load; a first
version, which looked for an extent before the value and asked whether
a file was inline on every write, cost one load more each (about 12,000
ticks more a block file's append and 11,900 more an inline file's later
read, measured the same way at 52f2b92).

The two rows in blocks on both are still above main, and a step trace
(detrytus `--trace`, fsd's user steps by function and caller, (25 less
5) / 20, at main, at 7f078eb and with the place cache, 2026-12-02) says
what they are. Of the append's 6,235 more steps at 7f078eb, 4,620 is
one node's sum: both sum the same three blocks a command, but a node's
sum covers its used words, and the leaf holding the file's records also
holds the inline files' values, 924 words more at five steps each. That
comes with keeping small files in the tree. Most of the rest is code:
the one `write_block` body through `&mut dyn`, and the size check's copy
of the inode. Of the later read's 4,224 more, about 1,760 is the size
check reading the inode (`iget`, a copy of its record on every read)
and splitting the position again (+1,254 and +506, by step trace). The
rest moved with the build, not the source: the
file server's `memcpy` then copied word by word when its two ends fell alike
against the three-tryte words and tryte by tryte when not, about 270
against 770 steps for an inode's 128 trytes, and where a copy's ends
fall shifts with every build. (It copies by words at any alignment
since 2026-12-03, 240 to 314 steps for the inode:
[The file server copies by words at any alignment](decisions/2026-12-03-the-file-server-copies-by-words-at-any-alignment.md);
and since 2026-12-05 with one
`tmove`, a few steps whatever the length:
[trylobite uses ISA 0.15](decisions/2026-12-05-trylobite-uses-isa-0-15.md).)
The place cache, which runs on neither
row, moved the 2,500-tryte read 6,040 steps higher (6,149 ticks) by
that alone: the same 55 copies a command, 5,478 steps more in them. Reading the size from the
inode cache without a copy took out the copy and cost more, since the
compiler then stopped inlining `iget` everywhere (4,128 steps more in
it on the same read). The empty file's `cat`, whose path no build of
this change touched, measured between 18,663 and 20,264 across them.

- **Steps** (`detrytus --stats`, step limit lifted, one hart; the
  tests' figures at 7f078eb, before the place cache, not measured
  again): `cp`'s
  test 10,434,827 on main and 10,187,434 inline (its budget 11.5M), the
  redirected-files test 19,690,451 and 17,858,837 (20M), the daemons
  test 9,543,136 and 9,211,945 (10M) and the two-writers test
  16,613,669 and 9,075,575 (20M). `make benchmark` takes 597,599,307
  steps against 586,390,825 (601,420,192 in the first version, 588,700,257
  at 7f078eb with the same 738 commits, not traced), with 738 commits
  against 762 (the superblock's `SB_SEQ` before and after,
  on a copy of its disk): its `tee` makes fewer, larger writes, which
  follows the write path's speed rather than measuring it.
- **The file server's image** is 92,859 trytes against 84,483, six
  pages (The file server).

## Paths

A path is names separated by slashes. One that starts with a slash
starts at the root; any other starts at the calling process's current
directory (below), and an empty path names nothing (`E_NOENT`). More
slashes between and after names do not count, and `.` and `..` are
ordinary entries, so `/a/./b/../b` is `/a/b`; the root's `..` is the
root. `tools/fs.py` has no current directory: its paths all start at
the root. A path has at most
`PATH_MAX` (243) trytes.

## Files and programs

A file is trytes. Two kinds use this:

- **Text**: one code point per tryte, 1 to 9,841.
- **Programs**: `EXEC_MAGIC` as the first word, the image's size in
  trytes as the second (`EXEC_SIZE`), then the program's image, in as
  many blocks as it takes: up to the top of a process's address space
  (`USER_TOP`, about 64.6 million trytes from `V_USER`), less what its
  heap needs. The magic word's first tryte is negative, which no text
  file's is.

## The file server's calls

The file server registers the name `fs` with protocol `FS_PROTOCOL`
(kernel.md, Names) before it takes a call. A client looks it up once,
waiting for it if need be, and treats a missing server or another
version as no filesystem:

```asm
        li    a0, SYS_LOOKUP
        la    a1, fs_name              # fs_name: .string "fs"
        li    a2, LOOKUP_WAIT
        sys                            # a0: the server, a1: its version
        li    t0, FS_PROTOCOL
        bne   a1, t0, no_files
        sw    a0, fs_pid
```

A file call is then a `call` to it (kernel.md, Messages for servers) with the
operation in `a2` and its arguments in `a3`, `a4` and `a5`; the reply's
first word, in `a0`, is the result:

```asm
        li    a0, SYS_CALL
        lw    a1, fs_pid
        li    a2, FS_OPEN
        la    a3, path
        li    a4, O_RDONLY
        sys                            # a0: a descriptor, or why not
```

The descriptor `open` gives is the kernel's (kernel.md, Descriptors): the
caller reads, writes, seeks and lists through it with the descriptor
calls, which reach the server as `IO_` operations with the file's
handle, and closes it with `close`:

```asm
        li    a0, SYS_READ
        mv    a1, s0                   # the descriptor
        la    a2, buffer
        li    a3, 243
        sys                            # a0: how many, 0 at the end, or why not
```

A path is a 0-terminated string in the caller's memory, and a buffer a
range of it: its page, or a block window it has (otherwise `E_FAULT`);
the server copies them with `copyin` and `copyout`. Each call fails
with `E_NOFS` when there is no disk or no filesystem on it (or
`E_NOPROC`, from the kernel, when no file server runs), `E_IO` when the
disk refuses a block or names one past its end, and `E_NOMEM` when the
kernel has no page for one of the server's windows (below). The
others are `E_NOENT` (no such name), `E_NOTDIR` (a name on the way is a
file), `E_NAMETOOLONG`, `E_BADF` (no such open descriptor, or not open
for this), `E_ISDIR`, `E_MFILE`, `E_INVAL`, `E_NOEXEC`, `E_EXIST`,
`E_NOSPC` (no free block beyond the reserve, for a call that does not free space), `E_NOTEMPTY`, `E_FBIG` (past a
file's last block) and `E_BUSY`.

| Operation | Call | Does |
|-----------|------|------|
| `FS_OPEN` (0) | `open(path, flags, mode)` | gives the caller's lowest free descriptor (of `NDESC`, 81), at position 0 of the file or directory. `flags` is below. `E_MFILE` when the caller has no descriptor free, or the server has `NFILE` (243) files open, found before anything is done. An open that fails makes no file and empties none: the server reserves the descriptor first and fills it after the commit, last (docs/kernel.md, Descriptors); only a caller whose process ends during the call can leave a file made or emptied that nobody holds. The server's twin: a file server that ends after its commit and before its reply leaves the change on the disk, and its caller hears `E_NOPROC`. A file `O_CREAT` makes has `mode` less the umask: a mode outside 0 to 0o7777 (`MODE_MAX`) is `E_INVAL`, checked only when a name is made, so a caller that leaves junk in the register can still open what exists |
| `FS_STAT` (5) | `stat(path, buffer)` | `STAT` (48) trytes at the word-aligned buffer, a word each but the times: `ST_INO`, `ST_TYPE`, `ST_LINKS`, `ST_SIZE`, `ST_MODE`, `ST_UID`, `ST_GID`, then `ST_ATIME`, `ST_MTIME`, `ST_CTIME` and `ST_BTIME`, two words each (seconds, nanoseconds), and `ST_BLOCKS`, the disk blocks its data takes |
| `FS_SPAWN` (6) | `spawnf(path, args, n)` | starts the program file at the path as the caller's child, with the `n` trytes of arguments at `args` in the caller's memory (Program arguments): the server reads its blocks into consecutive windows (the first stays where its cache read it if the rest fit after it), and gives them to `spawnas` with the caller as the parent: the child runs as the file's owner for a setuid file and in its group for a setgid one (Permissions). Anything but a program file is `E_NOEXEC` |
| `FS_UNLINK` (8) | `unlink(path)` | removes a file's name from its directory, and frees the file when no name is left. A directory is `E_ISDIR`, a name `.` or `..` `E_INVAL` |
| `FS_MKDIR` (9) | `mkdir(path, mode)` | makes an empty directory, holding `.` and `..`, with `mode` less the umask: `E_EXIST` if the name is taken, `E_INVAL` for a mode outside 0 to 0o7777, checked only when the name is free |
| `FS_RMDIR` (10) | `rmdir(path)` | removes an empty directory (`E_NOTEMPTY` otherwise); the root is `E_BUSY`, a name `.` or `..` `E_INVAL` |
| `FS_CHDIR` (11) | `chdir(path)` | makes the directory the caller's current one; a file is `E_NOTDIR` |
| `FS_GETCWD` (12) | `getcwd(buffer, n)` | the current directory's path from the root, ended with 0, to the buffer: its length. `E_NOROOM` (Unix's `ERANGE`) when it and its 0 need more than `n` trytes, `E_NAMETOOLONG` when it is longer than `PATH_MAX` |
| `FS_STATFS` (13) | `statfs(buffer)` | how full the disk is, four words at the word-aligned buffer: `SF_BLOCKS` (in the filesystem) and `SF_BFREE` (the free blocks less the reserve, floored at 0, as Unix's `f_bavail`: what an ordinary change can use, held blocks not among them: Transactions), `SF_INODES` and `SF_IFREE`. Inodes take no fixed room, so `SF_IFREE` is as many as `SF_BFREE` blocks would hold as leaves of inodes (`INODES_PER_BLOCK`, 344, each), and `SF_INODES` those and the ones in use. `bin/df` says them, so its Used (`SF_BLOCKS` less `SF_BFREE`) counts the reserve, and its Free is the host tool's `info` `free`, less `held`, less `reserve`, floored at 0 |
| `FS_RENAME` (14) | `rename(from, to)` | gives what `from` names the name `to`, in the same directory or another; a directory moved to another parent gets that as its `..`. A file already named `to` is replaced, and freed if that was its last name; the same file under both names is left alone. Below, what it refuses |
| `FS_UTIMES` (15) | `utimes(path, times)` | sets its access and modification times from four words at the word-aligned `times`: seconds and nanoseconds for each. Nanoseconds of `UTIME_NOW` (−1) set that time to now, `UTIME_OMIT` (−2) leave it, and any other outside 0 to 999,999,999 is `E_INVAL`. The change time becomes now |
| `FS_CHMOD` (16) | `chmod(path, mode)` | sets its permissions; a mode outside 0 to 0o7777 is `E_INVAL` |
| `FS_CHOWN` (17) | `chown(path, uid, gid)` | sets its owner and group, `KEEP_ID` (−1) leaving one as it is; any other negative is `E_INVAL` |
| `FS_UMASK` (18) | `umask(mask)` | makes `mask` (0 to 0o777, `UMASK_MAX`) the caller's file creation mask and gives the previous one; `KEEP_ID` leaves it, a read; anything else is `E_INVAL` |
| `FS_SPAWNAS` (19) | `spawnfas(path, how)` | `spawnf`, with its arguments and the ids to run the child as in a record at the word-aligned `how`: `SA_ARGS`, the arguments' address, `SA_N`, their length in trytes, and at `SA_RUNAS` the kernel's `RA_` record (`spawnas`, docs/kernel.md): the user and the group the child runs as, effective and saved, then its real user and real group, each `KEEP_ID` to keep the caller's. A record because `spawnf`'s call has no word left. Only a caller whose effective user is root may name an id: `E_PERM` otherwise; `E_INVAL` for an id below `KEEP_ID`, from anyone; `E_FAULT` for a record not all in the caller's memory; each before the path is looked up, so nothing starts. The supplementary groups stay the caller's. A setuid file still runs as its owner and a setgid one in its group, whatever is named, as a Unix exec after `setresuid` would, and the real ids are as named. `sbin/svcd` names all four, its service's user and group, so that the service has no root id to go back to and svcd never changes its own |
| `FS_BLOCK` (20) | `block(block, buffer)` | copies the block, as the disk holds it (not the server's windows, which may be ahead of it), to the page-sized buffer centred at `buffer`, for `sbin/fsck`, since only the file server may call the disk server (docs/kernel.md, The disk): 0, or the disk server's failure (`E_NOBLOCK` past the end, `E_IO`), `E_FAULT` for a buffer not all in the caller's memory, `E_PERM` for a caller whose effective user is not root. It needs no mounted filesystem |
| `FS_DEVICES` (21) | `devices()` | the devices descriptor, for granting names in `/dev` (Devices, below), making `/dev` first if the disk has none: the descriptor; `E_PERM` to any process but the server's parent (init), and after the first |

### Permissions

The server checks each call against the mode, owner and group of what
it touches, for the user its caller's process runs as: it asks the
kernel (`getcred`, docs/kernel.md, Users) for the effective user and
group ids and the supplementary groups at the start of every file call.
As on Unix, the owner's three bits count for a caller that owns the
file, the group's for one in its group, the others' for anyone else
(`MAY_READ` 4, `MAY_WRITE` 2, `MAY_EXEC` 1), and root (user 0) may do
anything but run a file that no class may run. A refusal is `E_ACCES`
(−30), or `E_PERM` (−21) for what only an owner or root may do.

| What | Needs |
|------|-------|
| any path | search (x) on each directory a name is looked up in, the last included: `E_ACCES` there, for a name that exists or not |
| `open` | read (r) for reading, write (w) for writing, both for both; a directory read; a file `open` with `O_CREAT` makes is the caller's whatever its mode |
| making a name (`open` with `O_CREAT`, `mkdir`), removing one (`unlink`, `rmdir`) or `rename` | write on the directory, both directories for `rename`, and write on a directory that `rename` moves to another parent, whose `..` changes. In a sticky directory (`MODE_STICKY`, 0o1000, as `/tmp` is on Unix) only the file's owner, the directory's or root may remove or rename a name: `E_PERM`. What a new name's group and setgid bit are is the rule in Who owns what is made, below this table |
| `spawnf` | x on the file; a directory is `E_ACCES`. With `MODE_SETUID` (0o4000) the program runs as the file's owner, effective and saved; with `MODE_SETGID` (0o2000) it runs in the file's group, effective and saved, its real ids and supplementary groups the caller's. Both go through `spawnas`, which takes the user and the group together, each `KEEP_ID` for a bit that is clear, and the real ids `KEEP_ID` always (so a program with neither bit also starts with `spawnas`). `FS_SPAWNAS` names the user and group that a clear bit leaves, and the real ids; naming any is root's |
| `write`, and `open` with `O_TRUNC` on a non-empty file | w on the file, as `open` checked. By a caller whose effective user is not root, either clears `MODE_SETUID` and `MODE_SETGID` on the file (Linux's rule: otherwise whoever may write a setuid program could run their own code as its owner), and moves its change time as any mode change does; root's keeps them, as `install` needs, and a file with neither bit is not touched. The group's execute bit does not matter: there is no mandatory locking here, so setgid is cleared regardless |
| `chdir` | x on the directory |
| `chmod` | the owner or root: `E_PERM`. An owner who is not in the file's group (and not root) finds `MODE_SETGID` cleared on a file, as at creation; a directory keeps it |
| `chown` | root gives anything to anyone; the owner may only give it one of its own groups, and that takes away setuid and setgid. Else `E_PERM` |
| `utimes` | the owner or root for any times; anyone who may write it for both now (`UTIME_NOW`, as `touch` asks) |
| `stat`, `getcwd`, `statfs` | nothing more |

A descriptor is checked once, when `open` gives it: reading and writing
through it, by its process or a child that inherited it, ask nothing
more, as on Unix (a write still clears setuid and setgid, by the
writer's identity at that call). The host tool checks nothing, and
makes what it puts root's, a program file 0o755 (`MODE_PROGRAM`) and
anything else 0o644.

A file or directory a call makes has the mode the call gave less the
caller's umask (`mode & ~umask`, as on Unix): a mask of 0o022 takes
write from the group and others. `open` and `mkdir` check the mode only
when they make a name; `chmod` ignores the umask. A mask holds only the
nine permission bits. A program that makes a new copy of a file or
directory (`cp`, `tar -x`) asks for the original's mode when it makes it,
so the copy is never wider than the original while it is written.

Who owns what is made, and its setgid bit, is one rule for `open`
with `O_CREAT` and `mkdir` (`Server::make`) and for `chmod`
(`Who::keeps_setgid`):

- The new name's owner is the caller; its group is the directory's when
  the directory is setgid, else the caller's group.
- A directory made in a setgid directory is setgid too, whatever the
  umask (the mask cannot reach that bit).
- A file asked for with `MODE_SETGID` keeps it only for root or a caller
  in the file's group. Otherwise it is made without the bit: anyone could
  else make a program in another group's setgid directory and run it in
  that group.
- `chmod` by an owner who is not in the file's group (and not root)
  clears `MODE_SETGID` on a file, as Linux does.
- A directory keeps the bit through both, which Linux does not do for
  `chmod`: the bit on a directory only passes a group on, so keeping it
  gives no one a group they are not in. This is by design.

Numbers 1 to 4 and 7 were `close`, `read`, `lseek`, `readdir` and
`write` before `FS_PROTOCOL` 2; they are descriptor calls on what
`open` gave now:

| Descriptor call | Does |
|-----------------|------|
| `close(fd)` | empties the descriptor; the file closes when no descriptor names it |
| `read(fd, buffer, n)` | copies up to `n` trytes from the position, and moves it past them: how many, never past the end of the file or of the block the position is in, so a caller loops until it gets 0. A directory is `E_ISDIR` |
| `write(fd, buffer, n)` | copies up to `n` trytes to the position, or the end with `O_APPEND`, and moves it past them: how many, never past the end of the block the position is in, so a caller loops. A write past the end grows the file, leaving holes; one past its last block is `E_FBIG`. A write by a caller whose effective user is not root clears `MODE_SETUID` and `MODE_SETGID` on the file, in the same transaction (Permissions); the caller is the process making this write call, found afresh for each one, not the one that opened the descriptor |
| `iocall(fd, IO_LSEEK, offset, whence)` | sets the position to `offset` from the start, where it is or the end (`SEEK_SET`, `SEEK_CUR`, `SEEK_END`): the new position. It may pass the end, but not the start, nor the largest word (`E_INVAL`) |
| `iocall(fd, IO_READDIR, buffer, 0)` | the next entry of a directory: its name to the buffer, `NAME_MAX + 1` trytes, ended with 0, and its inode as the result; 0 at the end. `.` and `..` come first, then the rest in name order. The position counts one per entry, and seeking back to 0 starts again. A file is `E_NOTDIR` |

`flags` is the access mode, `O_RDONLY` (0), `O_WRONLY` (1) or `O_RDWR`
(2), plus any of `O_CREAT` (3: make a file that is not there),
`O_TRUNC` (9: empty a file opened for writing) and `O_APPEND` (27:
write at the end each time). Being ternary digits that are 0 or 1, they
add as Unix flags OR together; any other value is `E_INVAL`. A
directory opens for reading only (`E_ISDIR`), and `read` or `write` on
a descriptor not open for it is `E_BADF`.

`unlink` and `rmdir` refuse, with `E_BUSY`, a file or directory that a
process has open, or that is a process's current directory, where Unix
would keep it until the last descriptor closes or the process moves.
`rename` refuses to replace a file some process has open (`E_BUSY`)
for the same reason, and never replaces a directory: one named `to` is
`E_ISDIR` for a file and `E_EXIST` for a directory, where Unix lets a
directory replace an empty one. A directory may not move inside itself
(`E_INVAL`), the root may not move (`E_BUSY`) nor be replaced
(`E_EXIST`), and neither name may be `.` or `..` (`E_INVAL`).

Descriptors are the kernel's, so a child inherits its parent's open
files, and the shell can point a program's standard input or output at
one (`<`, `>`, `>>`). Copies share the open file and its position. The
server keeps one record per open file, its handle the record's index,
and frees it when the kernel says no descriptor names it any more
(`NOTE_CLOSED`), before it takes any later call: so a file closed, or
held only by a process that ended, can be removed at once.

Each process has a current directory, kept by the server as well and
forgotten when the process ends. It is the root until the process calls
`chdir`. A program started from a file with `spawnf` starts in its
parent's current directory; one the kernel starts from its image
(`spawn`) starts at the root. The server finds a directory's path for
`getcwd` by climbing: each directory's `..` is its parent, and the
parent's entry for it gives its name.

The umask sits beside it: kept by the server per process, set and read
by `FS_UMASK`, passed to a child by `spawnf` as the current directory is,
and forgotten with the process. A process the kernel starts from its
image (`spawn`), or that a `spawnw` or `spawnas` caller other than the
server starts, has the default 0o022 (`UMASK_DEFAULT`). It is lost with
the server, which init restarts: every process then has 0o022 again, as
every current directory is the root.

## Devices

`/dev` is the server's, kept in memory (#297): a directory on the disk,
root's and 0o755, whose names are never read from the disk but come
from a table of the devices their servers registered. Each device is a
process of its own (`/dev/null`'s server does nothing else), and the
server only checks who may open it and hands the open on.

Who may register a name is a capability, as the disk's descriptor is
(docs/kernel.md, The disk). The server gives one devices descriptor,
once, to its parent, init (`FS_DEVICES`), and makes `/dev` then if the
disk has none. Through it init grants each device's server a descriptor
for its one name, and passes it on by inheritance at `DEV_FD`, with
`FD_NOINHERIT` everywhere else. The device's server registers the name
with that, and holds it while it runs:

| Call | Does |
|------|------|
| `iocall(devices, IO_GRANT, name, 0)` | a descriptor for the device `name` (one to 27 code points, no `/`, not `.` or `..`), its slot in the table taken now; a name granted again has the same slot: the descriptor; `E_INVAL` (a bad name, or this on a grant), `E_NOROOM` (26 names, all taken), `E_FAULT` |
| `iocall(DEV_FD, IO_MKDEV, mode, size)` | registers the grant's name as served by the caller's process, with permissions `mode` (0 to 0o777), the size `stat` reports (0 for none) and the time now: 0; `E_BUSY` (another server has it), `E_INVAL` |

A device is root's, of group 0, with the mode its server gave it. It
goes when its server ends (`NOTE_ENDED`), and its name is free to
register again. An `open` of it is checked against that mode as a
file's is, then given to its server with `pass` (docs/kernel.md,
Messages for servers), whose words are `PASSED`, this server's process,
the open's flags and 0; the device's server gives the descriptor and
answers the caller. `stat` says `T_DEV` (3), one link, the size registered, an
inode number of its own past any a disk has (3^15 and up), and the
registration's time for all four times. `IO_READDIR` on `/dev` lists
`.`, `..` and the devices, in the order of their slots.

The devices are programs of `sbin/`, which init starts from `/etc/init`
lines `device NAME PATH` (docs/kernel.md, The shell). All but
`/dev/log`'s, below, are built on trystd's `device::serve`: it registers the grant at `DEV_FD` (and closes
it), gives a descriptor (handle 0) for each open the file server passes
it, from that server alone, and answers its reads and writes. A read
gives up to 243 trytes at a time; a write is taken whole and kept
nowhere.

| Device | Server | A read gives |
|--------|--------|--------------|
| `/dev/null` | `sbin/nulld` | nothing: the end at once |
| `/dev/zero` | `sbin/zerod` | zeros |
| `/dev/random` | `sbin/randomd` | random bytes, 0 to 255 a tryte, from the kernel's entropy source (`SYS_RANDOM`, docs/kernel.md, Random numbers) |

`/dev/log` is `sbin/logd`'s, the log server (docs/kernel.md, Logs): each
open is a handle of its own, and it is written, not read.

`/dev/log` is 0o600 and the others 0o666, and `ls -l` shows them as `c`, Unix's character
devices (trystd's `FileType::is_char_device`).

Nothing else is ever in `/dev`. A name no server has registered is
`E_NOENT`, for `open` with `O_CREAT` too, so output sent to a device
whose server is not running fails at once rather than filling the disk
with a file of that name. Making, removing or renaming a name in it
(`mkdir`, `unlink`, `rename` in or out), and `chmod`, `chown`,
`utimes`, `chdir` or `spawnf` on a device, are `E_PERM`; `/dev` itself
may not be removed or renamed (`E_BUSY`). Whatever the disk holds in
`/dev` is hidden.

## The file server

The server is Tryst, `tryst/fsd`, which `tools/server.py` builds into
`servers/fsd/fsd-tryst.s` (`make kernel` builds it with the kernel's
Rust), a section with no start code: `servers/fsd/fsd.s` has its start,
the leaves it calls and the buffers it reads, and includes the section
after them. Its image takes `FS_PAGES` (5) pages, the only
built-in program of more than one (its `IMAGE_PAGES` word, kernel.md,
Memory): 70,494 trytes at f905edb, of the 88,573 five pages hold,
`servers/fsd/fsd.s` working the count out from the image's end. Built
with its debug asserts (`FSD_CHECKS=1`, which make and pytest read, and
`tools/server.py --checks`), it checks on every call that may change the
disk that the counts of blocks in use and held, which the free count and
the release read, agree with a walk of the two sets (`Fs::settle`); that
build is 70,731 trytes at f905edb, and any other has none of the checks'
code. A Rust
build of the same server came before it (removed 2026-12-22:
[The Rust fsd removed](decisions/2026-12-22-the-rust-fsd-removed.md)):
79,233 trytes at 4190fab, 82,482 at 3b2e3f4 (92,859 on
2026-12-02, six pages of 108,256; 84,483 at e227af2, before small files;
77,199 at 7c230dc; 2026-12-06: five pages, 71,346 trytes on main, 82,227
with the slot arrays below, 9,936 of them the arrays). Its stack runs down from `V_USER` like any process's, and
`fs_main` maps the `FS_STACK_PAGES` (1) pages below its own page at
boot, with one store into the lowest of them, so that no page is taken
while it serves a call: one the kernel had run out of then would end
the server with the call half done. `tools/server.py` checks that its
deepest chain of calls fits in what boot mapped, down to the lowest
word of those pages less the largest frame of its assembly
(`fs_slot_verify`'s 5 words), 29,508 trytes, a call through a pointer counted as
a call to every function whose address the compiled code stores, and fails
the build if it does not; it measures 5,823 at f905edb. The Rust build
took 11,871 at 4190fab (9,570 on 2026-12-06, 9,504 on 2026-12-03; 9,225 at
e227af2, 9,114 at 7c230dc, each then checked against a limit of 9,597
that dated from before stacks grew:
[The file server maps its stack at boot](decisions/2026-12-03-the-file-server-maps-its-stack-at-boot.md)).
The server's state, most of it the records of its `NFILE` open files,
then four sets of blocks (in use, fresh, freed and held) and each
process's current directory and umask (65,784 trytes in the Rust build,
measured on 2026-12-01), is in its heap (`brk`), not its image, where
those zeros would take pages.
Searching a leaf (a name's code points are its words' trytes) is a
binary search of the window's slot array in `servers/fsd/fs_find.s`: the word
offset of each item of the leaf in the window, in key order, a tryte each,
kept in memory only, so that the format on the disk has none
([Slot arrays for fsd's leaves: a prototype for #201](decisions/2026-12-06-slot-arrays-for-fsds-leaves-a-prototype-for-201.md)).
It is made by the walk that verifies the leaf as it is read,
and kept by the three calls tryfs's `node::insert`, `remove` and
`resize` make first through its `Store`; a leaf of more than 1,092
items is walked instead, as the server did before, from where the last
search in the same leaf ended (the leaf cursor, CONTEXT.md's Glossary) when the tree
has not changed since and the item there is no more than the key; and
summing a block, a node or a data block, is
`servers/fsd/fs_sum.s`, which `servers/fsd/fsd.s` includes with it: ISA 0.15's `wsum`, this
very sum as one instruction, over the words before the one counted as
0 and over those after it. Both were written for the Rust build, to
avoid its 64-bit arithmetic, which took dozens of steps for each number,
and the Tryst server calls them as its leaves for the same speed;
tryfs's `Store` lets a store do these its own way.

It keeps blocks in its `NWIN` (9) block windows, as a cache: a block
it needs and has not got is read into the window used least recently,
by an `IO_READ` call on the disk server's descriptor (`tryst/diskd`), while the
server, and so every call waiting for it, sleeps. The tree never needs
more than four blocks at once, so none it is using goes. A window that
changed is dirty until the commit writes it; one may be written early
to make room only if it is fresh, since nothing on the disk points to
it yet. Each window is a page the kernel makes (`window`) the first
time the server reads into it; with no free page for one, the call
fails with `E_NOMEM`. The server also remembers the last few inodes and
extents it read, each extent with its blocks' sums, until the tree
changes: a file read through looks up each extent once, not each block,
and a block of a remembered extent is checked against the sum
remembered for it. It reaches the disk server through `DISK_FD`, a
descriptor inherited from init, the only one the disk server gives out
(docs/kernel.md, The disk); without it every call finds no filesystem.
`FS_BLOCK` reads a block for root as the disk holds it, not from the
windows, which is how `sbin/fsck` reads the disk.

The server mounts the filesystem at its first call, and again after the
disk refused a block, walking the whole tree of the superblock it takes
and the nodes of the other's that differ (The superblocks,
Transactions); so a disk it cannot read
is `E_NOFS` and a damaged one `E_IO`, for every call until one mounts.
Nothing else writes the disk while it runs: only the file server holds
the disk server's descriptor, so its windows are never stale.

## The shell

`sh` (`bin/sh/main.tst`), which init starts from `/bin/sh` once the disk
and file servers are up, has eight file
built-ins. `ls [DIR]` lists a directory,
the current one when none is given, leaving out names that start with a dot: a
file's size and name, a directory's name and a slash. Given an option
first (`ls -l`, `ls -la`), it runs `/bin/ls` (`bin/ls/main.tst`) instead, which says each
name's type and permissions, links, owner, group, size and modification
time as Unix's `ls -l` does (`-a` keeps the names starting with a dot,
`.` and `..` among them). `cat PATH` prints
a file. `write PATH TEXT` makes the file hold the rest of the line,
replacing what it held; `rm PATH`, `mkdir PATH` and `rmdir PATH` make
the calls of those names. `cd [DIR]` moves the shell to the directory,
or to `/` with none, and `pwd` prints where it is; programs it starts
from the disk start there. `umask [MODE]` prints or sets the shell's
mask, and the shell's own `mkdir` and `write` make with it (0o777 and
0o666 less the mask); programs it starts inherit it. They say what
went wrong as Unix tools do, `sh: PATH: no such file or directory`,
and carry on.

A command that is neither built in nor one of the programs in the
kernel image (only `pingpong`) is a program file, which `spawnf`
(`FS_SPAWN`) starts: the path given, if it holds a slash, or else the file of that
name in the first of `$PATH`'s directories (`/bin:/sbin`) that has
one, as a Unix shell searches, with the line's
words (redirections left out) as its arguments. Nothing there, or
no filesystem, is `sh: no such program: NAME`; a file no one may run
(no x bit), or a directory, is `sh: NAME: permission denied`, and a
text file with an x is `sh: not a program: NAME`. The programs in `bin/` are
meant for `/bin`: besides `hello`, `fail` and `spin`, which tests run,
they are `echo`, `upper`, `wc`, `head`, `grep`, `sort`, `diff` and
`less` for text, and `cp`, `mv`, `touch`, `find` and `tar` for files,
and `ls`, `stat` (every field of an inode, its times to the nanosecond),
`chmod MODE PATH...` (an octal mode, setuid's 4000 included) and
`chown OWNER[:GROUP] PATH...` (names from /etc/passwd and /etc/group,
or numbers) for what the inodes hold; `cp` gives a new copy its
original's permissions, so a copied program can still be run;
`touch` sets an existing file's times to now
(docs/kernel.md, The shell). The system's programs are in `sbin/`, for
`/sbin`: the daemons (`svcd` and the services it starts, docs/kernel.md,
Services) and `fsck`, `ifconfig` and `ntpctl` (docs/kernel.md, Files).

## Program files

Every process runs from `V_USER`, so a program is assembled to run there
and needs no relocating: its image is what it holds from `V_USER − 1`
(the low tryte of its first word, at `V_USER`) upward. `spawnw`, given
the file's first blocks in consecutive block windows, checks the magic
word, makes the process with every page its image takes (its own at
`V_USER` and as many above it as it needs, zeroed), and copies in what
the windows hold. A file longer than the windows leaves the process
waiting (`ST_LOADING`, `loading` in `ps`): the file server reads the
next blocks into the same windows and hands them over with `loadw`, as
many rounds as the file takes, and the process starts at `V_USER`, once
the last is in, with `gp` at `USER_GP`, as `spawn` starts a built-in
program. If the loader ends first, the waiting process is ended too, as
killed, and so it is when the loader gives it up (`loadw` with
`LOADW_ABANDON`), as the file server does when a later block cannot be
read or fails its sum, so a damaged program no longer leaves a child
waiting for blocks that never come. One given up is nobody's child, so
its slot goes back as soon as it ends: the spawn's caller hears only
`E_IO`, never its number, and could not wait for it. A spawn whose
first block fails its sum answers `E_IO`, as one whose damaged extent
follows a hole now does (that one answered `E_NOEXEC`). An inline
program (Small files) has no block: the server copies its value into a
window and hands the kernel that, its leaf's sum already checked. Its stack's top is `USER_SP`, `V_USER`,
just below the image: its environment and arguments go there (Program
arguments), and `sp` starts below them, from where the stack grows down
through the lower half of the page and on into pages the kernel maps as
it reaches them (docs/kernel.md). The program's heap starts at the page
after its image's last (`brk(BRK_QUERY)` says where). `spawnas` loads a
program the same way; it differs from `spawnw` only in the ids the child
runs as, which it reads from a record of four in the caller's memory,
effective and saved user and group, then real user and group
(docs/kernel.md, System calls), where `spawnw` takes one user id in a
register.

A program for the disk is a file of its own, assembled where it loads
and runs:

```asm
        .include "../include/layout.s"
        .compress
        .section hello, V_USER, V_USER
        .gp   USER_GP
hello:  ...
        .nocompress
```

## Program arguments

A program started with `spawnw` or `spawnas` (and so with `spawnf` and
`FS_SPAWNAS`) gets arguments, as a C program gets `argc` and `argv`: it
starts with `a0` the number of them and `a1` the address of `argv`,
where a word per argument holds the address of its string, ended by 0,
and a 0 word follows the last. The parent names a block of at most
`ARG_MAX` (59,049) trytes in its own memory, over as many pages as it
takes, the strings one after another, each ended by 0 (the last may end
at the block's end instead); `spawnw` copies it to the top of the
child's stack, just below its environment, and builds `argv` below the
strings, as Unix's exec lays out a new stack; `sp` starts below `argv`.
The block is read in the parent's memory whoever calls, so the file
server passes its client's `args` and `n` straight to `spawnas` without
copying them. A count out of range is `E_INVAL`, a block not all in the
parent's memory `E_FAULT`, and no program starts. A count of 0 starts
the program with no arguments: `a0` is 0 and the list is just its 0
word.

Every spawn, `spawn`, `spawnw`, `spawnas` and so `spawnf`, also gives
the child an **environment**: `NAME=value` strings, each ended by 0,
then an empty string, at most `ENV_MAX` (59,049) trytes, which it finds
at `a2`, at the very top of its stack, above the argument strings. It is
a copy of the parent's: the block the parent last named with `environ`
(docs/kernel.md, The environment), or the one it started with. So the
file server's `spawnas` gives a program its client's environment, not
the server's, without the protocol changing.

The shell gives a program the words of its command line, split at
spaces, the command first as typed (`wc`, or `/bin/wc`), without the
redirections. Quoting keeps a space, `|`, `<` or `>` in a word, as in a
Unix shell: `'...'` and `"..."` (where `\"` and `\\` are `"` and `\`),
or `\` before one character; `""` alone is an empty argument. `echo` says its arguments; `wc FILE...` counts each file
named, with a total for two or more, and standard input with none.

```text
$ wc notes more
1 2 12 notes
2 3 14 more
3 5 26 total
```

## The host tool

```bash
tools/fs.py new disk.img 243 notes.txt $(tools/fs.py programs bin sbin)  # in /bin and /sbin
tools/fs.py ls disk.img
tools/fs.py ls disk.img bin
tools/fs.py mkdir disk.img docs
tools/fs.py put disk.img README.md docs          # into a directory
tools/fs.py put disk.img notes.txt docs/old      # or at a path
tools/fs.py cat disk.img docs/old
tools/fs.py rm disk.img docs/old
tools/fs.py put disk.img bin/hello/main.tst           # built first: /bin/hello
tools/fs.py mkdir disk.img etc
tools/fs.py put disk.img etc/init etc/init       # what init starts (kernel.md)
tools/fs.py check disk.img                       # fsck: says what is wrong
detrytus run shell.s --disk disk.img
```

Everything the host tool makes or changes is stamped 2026-01-01 00:00
UTC (`tools/fs.py`'s `BUILD_TIME`, passed as `TRYFS_TIME`), where the
benchmark's clock starts, not with the host's time (#304). The same
tree so builds the same `disk.img` on any day, and a boot does the same
work: with the guest's clock past every file's times, each file's first
read writes its access time (relatime, Inodes). `TRYFS_TIME=SECONDS`
in the environment stamps another time; set empty, the host's.

`tools/fs.py` is a Python front end over `tools/rust/tryfs`, a host
program built on `crates/tryfs`, the crate the file server's Tryst
tryfs is a port of, which it builds with `cargo` the first time (or runs the one `$TRYFS`
names). That program takes the commands above and more (`mv`, `rmdir`,
`chmod`, `chown`, `utimes`, `stat`, `info`, `get`, and `size`,
`extent-len` and `short-key`, damage for tests) on an image, and
answers in lines of JSON, which is how the tests read a disk:
`tools.fs.Filesystem` wraps it. `info` gives the filesystem's numbers
(`blocks`, `disk_blocks`, `inodes`, `next_ino`, `root`, `seq`, `boot`),
`reserve`, the free blocks only a change that frees space may take,
`supers`, each superblock's state as mounting found it (`good`,
`damaged`, `missing` or `tree damaged`) and its commit, `super`, the one
the filesystem's state is from, `free`, the blocks the mounted tree and
boot record leave, held ones included since the next commit frees them,
and `held`, those the older superblock alone still needs.

A command that changes the image ends with two commits, the second of
nothing (`Fs::commit_both`), so both superblocks name its tree: an image
made on the host falls back to the same state from either, holds no
blocks, and has the boot record in block 0 whichever block the first
commit wrote. A new image has commit 2 in block 0 and commit 1 in block
1.

Images are detrytus disk files, two bytes per tryte, as long as the
filesystem. The tool checks an image when it opens one, as `check`
does: mounting walks the tree and checks each node's sum, the sum its
parent records, its level and that no block is used twice, and then
every key must be in order, every entry must name an inode that is
there, every inode must be reached from the root with as many links as
names, extents must stay within their file's size, an inline value must
be a regular file's, with no extent beside it, `⌈size / 3⌉` words for a
size of at most `INLINE_MAX`, and the superblock's
counts must be right (`crates/tryfs/src/check.rs`). `check` says
first what mounting found wrong with either superblock: `superblock 1:
damaged (its sum or its fields are wrong)`, `none of this version` or
`commit N's tree is damaged`, and, when block 0 is damaged or missing
on a disk with a boot record, `the disk may not boot until the next
commit rewrites block 0`. A disk that does not mount it cannot walk: it
says `damaged (-14)` (`E_IO`), or `no filesystem (-4)` when neither
superblock is there. Inside the machine, `sbin/fsck` runs the same
checker, its port to Tryst, on the mounted disk (docs/kernel.md, Files),
and says more of one that does not mount: `both superblocks are unusable
(their sums or their fields are wrong)` when none is sound, else the node
its walk of the newest tree finds wrong, the root among them when it is
not the node the root table records. The port also refuses some damage
the tool does not
(docs/decisions/2026-12-25-damaged-disks-in-tryst-only.md). The tool
refuses a name, text or path that does not fit.
Given an image assembled by `detrytus asm`, or a `.s` file, which it
assembles with `detrytus` first, `put` and `new` store it as a program
file, named after the file without `.dti` or `.s`, in `/bin` unless a
path is given (in `/sbin` for a file in a directory named `sbin`), and refuse one that does not lie between `V_USER − 1`
and `USER_TOP`. `cat` refuses a program file, and `rm` a
directory with anything in it.

## Later

- A repair mode for `fsck`: link counts, directory sizes, the
  superblock's counts, entries naming nothing, and unreachable inodes
  into a `lost+found`. It has to go through the file server, which
  keeps the disk and its own idea of what is on it.
- Snapshots: since nothing reachable from a superblock is written
  over, keeping an old root is most of one, and the root table has
  room for its entry.

## Credits

The design borrows its ideas, not its code, from others' work:

- **bcachefs**, by Kent Overstreet and its contributors: one B-tree of
  keyed items for inodes, directory entries and extents, extents keyed
  by where they end, and a superblock that commits a transaction. Eelco
  pointed us at it, and at its move from C to Rust, which showed how a
  filesystem's format can live in one Rust crate. Nothing here is
  read from its sources or shares its on-disk format.
- **btrfs** and Ohad Rodeh's "B-trees, Shadowing, and Clones" (ACM
  Transactions on Storage, 2008), the copy-on-write ("shadowing")
  B-tree that btrfs is built on: copying each changed node, and those
  above it, to free blocks, so the old tree stays whole until the
  superblock moves. Keeping no free map, and finding free blocks by
  walking the tree at mount, is our own simplification for small
  disks; both of them keep one.
- **Linux's relatime**, for when reading moves the access time.
