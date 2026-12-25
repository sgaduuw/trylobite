# 2026-12-25 · Damaged disks: fixed in the Tryst filesystem only

Six kinds of disk with sound sums and records no filesystem writes crashed
`tryst/tryfs`, hung it, or passed as sound. They are fixed there, and not in
`crates/tryfs`, which only the host's disk tool still uses and which will go.
So the two now differ: the host's `check` can crash on such a disk, or call it
sound, where the file server and `sbin/fsck` refuse it.

**A mount refuses** (`Fs::walk`, `boot_fits`):

- an inner item whose value is not a block and a sum;
- an extent whose key is not three words, since `rm` frees what a record of
  that kind names, whatever its key's length;
- an item longer than an eighth of a node, since a split around one may not
  make room for the item put in;
- a key out of order, or outside what its parent's keys give its leaf, since a
  walk finds it and a search for it does not: `rm` looked for such an extent
  for ever;
- a boot record whose end is past what a word holds.

Refused at the mount, not where each is used: the mount walks every node
anyway, and one check there covers every reader after it. The mount falls back
to the older superblock's tree, as for any other damage.

**The cost:** when both trees hold such a record, the machine does not boot from
the disk (`init: cannot start /bin/sh`). Before, it ran until the record was
used. An extent outside the disk was already refused this way.

The keys' check is about 150 steps an item: a boot from a disk of 1,500 small
files took 2,414,676 steps with it and 1,724,755 without (measured 2026-12-25).
An inner node's first key is not looked at. No search reads it, and it may
well be past the next: a delete that empties the first leaf leaves the second's
key first, and lesser keys put in later may split that leaf.

**The checker** (`collect`) stops at a child that is not one level below its
parent. It walked without end into a node that named itself.
It passes by an inner node's first key too: it called a sound disk damaged after
such deletes. The host's `check` still does.

The tests are `tryst/tryfs/damaged_tests.tst`.
