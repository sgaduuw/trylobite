# 2026-12-05 · The extent cache keeps the sums, and a leaf search starts where the last ended (#189)

After diskd's count, the top of the httpd profile was the file server's
`fs_find` (0.27 steps a byte): one download made 93 seeks, 76 of them
for data blocks, each a walk of the leaf from its first item, about 4,200
steps. `read_block` skipped the tree only for a block already in a window
and checked; one loaded for the first time took a seek for the sum its
extent records, since the extent cache kept where an extent was but not
its sums. The leaf walk passed, a word an item, every item before the
key: in a leaf of a few hundred, every earlier inode's.

- **The extent cache keeps each extent whole.** An entry is the inode,
  the first file block and the `Extent`, sums and all (4 entries of 17
  words, where they were 4). `bmap_sum`, and through it `read_block`
  and `bmap`, answer from it before any lookup, and `bmap_sums` (a
  program load) takes a cached extent per run. Its invalidation is the
  one it had: every change to an extent item is a `put` or a `delete`,
  whose `forget_for` drops the inode's entries, and an abort, a mount or
  a reset forgets all. A block found through the cache is checked
  against the cached sum, the extent's own as the leaf held it, so
  nothing the lookup checked is lost: the lookup's walk checks nodes,
  not the data block.
- **A leaf search starts where the last one in that leaf ended.**
  `Fs::find_in`, used by `seek` and `find_value`, remembers the leaf's
  block, the position found and the generation, and starts the next
  search of that leaf, at that generation, there. Items are in key
  order, so those before the position are less than the item at it:
  when that item is no more than the key, they are less than the key
  and skipped. When it is more, the walk starts again from the first
  item. The check costs nothing extra, being the first comparison the
  walk makes anyway (`node::find_from`, and `fs_find`, which takes the
  start in `fs_found`'s first word and goes back to `N_ITEMS` on a
  "more" at it). Rejected: keeping the key sought and comparing it
  first, a copy and a comparison more every search. The generation is
  what makes a reused block safe: a committed leaf that changes is
  copied and its block freed, and two commits on the block may hold
  another leaf, its items elsewhere, while the cursor still names it,
  since only a search of a committed leaf replaces the cursor (a put or
  a search of a fresh leaf leaves it). Only a leaf checked against its
  parent's sum is remembered, so that one read again from the disk
  within that generation is the same node with its items where they
  were: not a fresh one, which may be written early and read back
  checked by its own sum alone, nor the root a delete gave way to,
  checked the same way until the commit (`Fs::child`). A start at or
  past a leaf's end is taken as the first item, by `find_from` and
  `fs_find` alike (unreachable from `find_in`, which keeps only a
  position before the end of a leaf that cannot change at its
  generation). `fs_find` moved to `user/fs_find.s` for a test of its own
  on the bare machine (`tests/test_fs_find.py`).

Measured as for diskd's count (one download of 1,476,822 bytes over
`--net user --forward --live`, the profiling detrytus e94591b without
the JIT, matched builds): 4,653,764 steps, 3.15 a byte, on main 02dce20;
4,312,233 (2.92) with the sums cached; 4,233,015 (2.87) with the cursor
as well. Seeks went from 93 to 24 (`bmap_sums` from 76 to 7, an extent
of 12 blocks a seek), counted as the entries of `seek` in the profile.
`fs_find` went from 393,652 steps to 91,651, then 10,410; the file
server's share from 860,036 to 434,092. Its stack is unchanged (9,498 of
29,520) and its image grew from 70,491 trytes to 71,163, within its five
pages (`FS_PAGES`, 88,573 trytes).

**Tests.** In tryfs: a block of a cached extent read for the first time
costs one load and no node; such a block is still checked against its
sum; the cache is forgotten on a rewrite in place (same block, a new
sum), an overwrite's split, a partial write, an abort and a truncation;
`bmap_sums` answers the same cold and warm. The model test's random read
unchecks the file's blocks first, so a stale sum fails it: dropping the
extent forget from `forget_for` fails the forget test and the model test.
For the cursor, `node::find_from` from every item of a leaf agrees with
`find` for keys around each; seeks in rising, falling, back-and-forth
and shuffled orders agree with every key the checker walks, on a tree of
several leaves, after a change, after its commit and after an abort; and
a seek after one in the same leaf reads under a quarter of the words;
a cursor whose block now holds another leaf, after rounds of puts and
commits with no search between, is not used (the review's test: without
the generation check it is the one that fails); the root a delete gave
way to is not remembered until the commit. Turning the cursor off fails
the words test, letting it serve any leaf fails the agreement tests, and
taking out the restart fails them and much of the suite.
`tests/test_fs_find.py` asks the machine's `fs_find` every question from
every start, the end and past it included; jumping past the restart, or
starting past the end where it is, fails it.
