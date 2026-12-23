# 2026-12-02 · Small files live in the tree

A file of a few hundred trytes took a whole block of 19,683, and every
first read of one loaded and summed that block. Format 6 keeps a
regular file of at most `INLINE_MAX` trytes as the value of a
`[ino, K_INLINE]` item, in its leaf (docs/filesystem.md, Small files).
`FS_VERSION` 6, no converter: a disk of format 5 is rebuilt, as for
earlier formats.

- **Inline or extents, never both.** A write to a file with no extents
  that ends within `INLINE_MAX` goes inline; any other write to an
  inline file moves it to block 0, fresh and summed, and deletes the
  item, in the same transaction. One rule, checked by `goes`, so no
  file is ever read from two places, and the checker refuses one that
  has both. A truncation deletes whichever the file has and does not
  move a file back, which keeps the rule simple (Eelco's call); an
  emptied file has nothing to move, so its next small write goes
  inline.
- **2,187 trytes (3^7).** The value is then 729 words, so an inline
  item is under an eighth of a leaf and a leaf holds at least eight:
  a full leaf splits as it would for any item. The aim is a web site's
  small HTML, CSS and icon files; what was measured is a `make
  BLOCKS=243` disk, where it covers 10 of the 71 files, every file of
  `/etc` and two small programs, most programs being larger (2026-12-02).
- **No sum of its own.** The leaf's sum covers the value, so damage is
  found as a node's is, and `E_IO`, never wrong trytes.
- **In place, never through an Item.** `size_value` sizes the item in
  its leaf and returns where its words are; the caller reads or writes
  them there. `tree::Item` (15 words) and `VALUE_MAX` stay as they were,
  since a value-sized buffer would not fit the file server's stack.
- **One call for every reader and writer.** `read_at` and `write_at`
  hide which a file is, so the host tool and the file server share them,
  and a program's header is read from a window whatever holds it
  (`spawn` copies an inline program's value into one).
- **The size decides which lookup.** A file past `INLINE_MAX` cannot
  be inline (a size lags its data within a call, never leads it), so
  `write_at` and `read_at` go to its blocks without asking the tree;
  a file within it is nearly always inline, so `read_at` asks for its
  value first. The spec's anti-goal is a slower read path, since httpd
  reads on every request: the first version looked for an extent before
  the value and asked on every write whether a file was inline, one
  load more each, which in fsd ticks was about 12,000 a block file's
  append and 11,900 an inline file's later read (measured at 52f2b92).
  The inode the caller has just read is cached, so the size costs no
  lookup.
- **A repeat read of an inline file loads its leaf alone.** `read_at`
  remembers where it found a value (`vcache`, CACHED places like
  `icache` and `ecache`), each with the tree's generation, a count that
  every change to the tree moves on (`forget_for`, where put,
  size_value and delete start, so the splits and copies they make are
  inside it); an abort, a mount or a reset empties the cache. A place is
  used only at its own generation, so its validity never rests on
  reasoning about which keys a change moved. It is used only while the
  leaf's slot is still checked: a leaf read again from the disk takes
  the lookup, which also asks the parent whether it is the node written
  there, as `read_block` takes a lookup for a block not checked. In fsd
  ticks a later read of a 243-tryte inline file went from 11,729 to
  7,201 over an empty file's (6,640 for a cached block on main).
- **What the block rows' excess is** (a step trace, fsd's user steps by
  function and caller, 2026-12-02). Of an append's 6,235 more steps
  than main, 4,620 is a node's sum: a node's sum covers its used words,
  and the leaf holding a file's records also holds the inline files'
  values (924 words more there, five steps each). That is the price of
  small files in the tree. Of a later block read's 4,224 more, about
  1,760 is the size check's `iget` (a copy of the inode's record) and a
  second position split (+1,254 and +506, by step trace); the rest
  moves with the build: fsd's `memcpy`
  copies word by word only when its two ends fall alike against the
  three-tryte words, about 270 against 770 steps for an inode, and
  where they fall shifts with the image, so a change that runs on
  neither path moved a block read by 6,040 steps. Reading the size from
  the inode cache without the copy made the compiler stop inlining
  `iget` and cost more everywhere, which is why an earlier try at it
  measured worse. Taking the second `iget` out cleanly means the caller passing
  the inode it already holds (a signature change to `read_at` and
  `write_at`); left, since the build's own movement is larger than what
  it would save.
- **The file server took a sixth page.** Its image grew from 84,483 to
  92,859 trytes (2026-12-02, against e227af2, `fs_end - V_USER`; 92,802
  before `read_at`'s size check on an inline value, 91,755 before the
  place cache), past
  the 88,573 five pages hold, after cuts in the same change (one
  `write_block` body through `&mut dyn`, `up` never inlined) took back
  what they could; `user/fsd.s` works out `FS_PAGES` from the image's
  end, so it became 6 by itself, two more pages of RAM. Its stack is
  9,504 of 9,597 (9,225 before), 93 spare, which is now the tighter of
  the two limits.

**What it saves and costs**, measured 2026-12-02 against main (e227af2,
in a worktree of its own), one hart; docs/filesystem.md, Small files,
has the table. A `make BLOCKS=243` disk has 9 more free blocks (114
against 105: 10 files' blocks, less one boot block for the bigger
kernel), the smallest disk `make` builds is 134 blocks against 144, and
100 files of 500 trytes take 5 blocks, not 100 (the host tool). In fsd
ticks from `ps` ((n = 25 less n = 5) / 20, seed 1958, a 243-block disk),
the first read of a 243-tryte file after boot is 26,765 cheaper, a
`cp` onto one 52,840 cheaper and an append to one 30,721 cheaper; an
append that moves a file to a block costs 137,645 more than an append
into a committed block that it reads first. A later read of an inline
file costs 561 more than one of a block in a window, over an empty
file's. An append to a file in blocks is 7,203 above main and a later
read of one 10,373, with no lookup more (counted in loads by the
crate's tests); see "What the block rows' excess is" above, and the
empty file's `cat`, a path no build of this change touched, moved by up
to 1,601 between five builds. `make benchmark` takes 597,599,307 steps
against 586,390,825, with 738 commits against 762 (588,700,257 at
7f078eb, with the same 738 commits; not traced).

The step budgets did not move: the four that write much all fell (one
hart, `detrytus --stats`, step limit lifted): `cp` 10,434,827 to
10,187,434, redirected files 19,690,451 to 17,858,837, daemons
9,543,136 to 9,211,945, two writers 16,613,669 to 9,075,575 (at
7f078eb, before the place cache, not measured again). The
reserve's peaks with an inline file at `INLINE_MAX` (`reserve_tests`):
an unlink 5, a truncation 3, a rename replacing it 8, the worst call
still 9 of 27.

- **Limits.**
  - A truncation never moves a file back inline, so a file that grew
    past `INLINE_MAX` once keeps a block until it is emptied.
  - A first read of an inline file, or one after any change to the
    tree, is one lookup, where a block in a window with its extent
    cached is none.
