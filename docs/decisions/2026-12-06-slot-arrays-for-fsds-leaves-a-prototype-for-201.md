# 2026-12-06 · Slot arrays for fsd's leaves: a prototype for #201

#201 asked whether a leaf should find an item by binary search (a slotted
page, or fence keys), at the cost of an on-disk format change. This is the
same lookup with no format change: fsd keeps, for the leaf in each of its 9
block windows, an array of where each item starts, in memory only.

- **What it is** (`user/fs_find.s`, `user/rust/fsd/src/win.rs`; **Slot
  array** in the [Glossary](../../CONTEXT.md)). A window's record is
  three words (how many items the array has, N_USED as it saw it, and
  the window's residency number) and then 1,092 trytes (`FS_SLOT_CAP`, a
  leaf of 6 words an item, the least a real key and value make).
  `fs_find` binary-searches it; a leaf of more items is walked, as
  before, and so is any leaf the array could not be made for.
- **How it is made**: `node::verify` already walks every item of a node it
  reads from the disk, in Rust, about 25 steps an item. It now asks the store
  (`Store::verify_items`, `None` by default, so the host's store and the
  crate's tests keep the Rust walk), and fsd's answer is `fs_slot_verify`,
  the same checks in assembly (0 <= N_COUNT <= N_USED <= `ROOM` on whole words,
  which it makes itself: the Rust's `as usize` sees 32 bits; `KEY_MAX` words at
  most in a key, `ROOM` in a value, none below 0, N_COUNT items ending at
  N_USED), which notes where
  each item starts as it goes: no walk of its own. The first version walked
  a second time, on the leaf's first search, and with 9 windows thrashing
  (773 loads for 1,000 random lookups) that walk, 6.95M of 120M steps, ate
  most of the gain: 1,000 lookups were 2% cheaper, not 11%. A leaf that
  nothing verified (a split's right half) is made by its first search, which
  returns 1 and has `sys::find` call `fs_slot_verify` and ask again.
- **How it is kept**: `node::insert`, `remove` and `resize` are the only
  places an item is put in, taken out or resized in a node; each calls the
  store first (`item_added`, `item_removed`, `item_resized`), and fsd shifts
  the entries after it (`fs_slot_add`, `fs_slot_del`, `fs_slot_resize`).
  A split (`room_at`, tree.rs) moves words with `copy_words` and sets N_COUNT
  and N_USED, so it has no call. Every other change of a node is of words
  inside an item's key or value, or of the header's sequence number and sum.
  A `copy_to` of the same leaf to a new block (copy on write) and a copyin
  into it (`mark_dirty`) keep the array, which matters: dropping on
  `mark_dirty` rebuilt the leaf's array for every write to an inline file,
  13.8M steps (3.6%) in creating 2,000 files.
- **Identity** (**Window residency number** in the
  [Glossary](../../CONTEXT.md)): every block `Windows` puts in a window
  (`read_into`, `zero`, `scratch`) gets a number from one counter
  (`Win::id`; kept by `copy_to`, which moves the same leaf), the record
  stores the one it was built for (`SL_ID`), and a search with another
  builds it again before anything else. It is the only way an array is
  tied to its leaf: there are no drop calls, so none can be forgotten
  (an earlier version had them, and the net below to catch a missed
  one). It is passed to `fs_find` and to `fs_slot_verify` as a whole
  word in memory; if the asked-again `fs_find` still says no array,
  `sys::find` walks (k = `NWIN`) rather than use a result that is not an
  answer.
- **The net**: a search compares the array's count and used with the leaf's
  N_COUNT and N_USED and has the array made again if they differ. That is how
  a split's cut leaf is seen, and a call the Rust forgot to make; it cannot
  see two changes that leave both numbers as they were (an item out and
  another of its size in, with no call). A prototype's fall-back-on-doubt,
  not a proof: the calls above are what keep the array right.
- **fsck and fsd agree on lengths**: `node::verify`'s own item loop (what the
  on-machine fsck runs, with no `verify_items`) now reads each item's key and
  value length as a whole word too (`node::lengths_sound`), as the header's
  counts and `fs_slot_verify` do; before, `as usize` on riscv32 took a length
  of 2^32 + 3 for 3, which fsck accepted and fsd's assembly rejected. Not run
  in the guest: a disk fsd refuses to mount (it walks the whole tree, so it
  rejects the crafted leaf) cannot boot a shell to run fsck, and the host's
  usize is 64 bits, so a host test cannot see the difference; the crate's unit
  test checks the predicate on those words.
- **Out of order**: `node::verify` never checked key order, and still does
  not. On a leaf whose items are out of order but whose sum is right, the walk
  and the binary search can answer differently (neither is right: both name
  an item boundary). Left as it is for Eelco to decide.
- **Inner nodes** have arrays too (`verify` makes one for every node), kept
  the same way, but `node::child_for` does not use them: it walked 19 items
  an inner node in these tests, 1.7 to 3.9% of the steps, and a binary search
  would save perhaps a third of that.
- **Space**: the image 71,346 trytes before, 82,227 after (9,936 the arrays: nine records of 1,104 trytes),
  of the 88,573 five pages hold (`FS_PAGES` stays 5). The deepest chain of
  calls 9,498 before and 9,570 after, of 29,520 and 29,508 (the largest frame
  of the assembly, which the stack check counts, is now `fs_slot_verify`'s 15
  trytes, from 3).
- **Steps** (detrytus e94591b, no JIT, shell.s of each tree; workloads as
  in #201's profile): creating 2,000 entries 467.7M to 365.8M (-21.8%);
  `ls` of the 2,000 entries 151.9M to 98.4M (-35.2%); 1,000 lookups 121.0M to
  102.5M (-15.3%); the whole test suite (2,057 runs, the new tests and
  `test_fs_find.py` left out of both) 9,926.9M to 9,817.1M (-1.1%), where
  `fs_find` was 106.3M (1.07%) and the search, its upkeep and `fs_slot_verify`
  (which takes over the Rust `node::verify`'s 19.6M) are 41.0M (0.42%).
