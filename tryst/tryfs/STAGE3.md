# What stays for Tryst stage 3

crates/tryfs's tests are carried to the Tryst tree as `#[test]`
functions of the same name, or, for a `#[should_panic]` test, as a
`panic_*.tst` program that names it on a `// carries:` line. The tests
below are not carried, each with what it needs that Tryst does not have
yet. `tools/tryst-carried` (run by `make tryst-test`) fails when a Rust
test is neither carried nor listed here, so a test added to the Rust
crate is carried or listed in the same change.

A list entry is one line, `` - `name` ``, then what the test needs.

## A heap

Tryst stage 2 has fixed arrays and statics, no heap: a MemStore is one
of four fixed disks of at most 729 blocks (mem.tst), and a list is a
fixed array and a count.

- `every_call_that_frees_space_fits_the_reserve_on_a_three_level_tree`
  (reserve_tests.rs): a 7,000-block disk, past a MemStore's, mounted
  afresh from a copy hundreds of times. It is the reserve's sizing,
  which include/layout.s and CONTEXT.md cite from the Rust run.
- `every_cut_leaves_the_state_before_or_after` (power.rs): the script's
  25 disk images held at once (`images`), and each state, a map of every
  path to its contents (`State`).
- `every_cut_in_one_mount_leaves_the_state_before_or_after` (power.rs):
  the same images and states.
- `every_torn_superblock_length_is_before_or_after` (power.rs): the same.
- `a_torn_superblock_heals_at_the_next_commit` (power.rs): the same
  images.
- `a_superblock_torn_past_its_summed_words_is_whole` (power.rs): the
  same images and states.
- `the_last_but_one_tree_survives_a_cut_in_the_next_commit` (power.rs):
  the same images and states.
- `a_reboot_between_two_cuts_keeps_the_fallback` (power.rs): the same.
- `the_script_keeps_inline_files_moves_one_and_splits_a_leaf_growing_one`
  (power.rs): the same images, and reserve_tests' `leaves`, a Vec of
  Vecs.
- `every_cut_of_a_delete_at_the_reserve_is_before_or_after` (power.rs):
  a state before and after (`State`) to compare each cut's with.
- `a_torn_release_superblock_is_after` (power.rs): the same.
- `the_commit_after_a_release_restores_the_fallback` (power.rs): the
  same, through `falls_back`.

## Binary

- `an_image_with_a_tryte_past_its_range_is_refused` (tests.rs): the
  host's disk image file, little-endian i16s, and a loader that refuses
  one outside a tryte's range. A MemStore has no image file (mem.tst
  copies disks), and Tryst has no binary data to read one from.

## Nothing to convert

- `a_negative_word_is_no_index_in_tests` (consts.rs): a
  `#[should_panic]` test of `index`, which turns a Word into a usize.
  Tryst has no usize, so there is no conversion to refuse; Bits refuses
  a negative block itself (the panic_negative_*.tst programs).
- `an_index_past_a_word_aborts_in_tests` (consts.rs): the same.

One test is not in crates/tryfs/src, so tools/tryst-carried does not
read it: `typed_views_equal_the_raw_constants`, which
crates/trystd/build.rs writes into the layout.rs it generates, checks
that the usize and Word views of include/layout.s's numbers equal the
raw ones. layout.tst (tools/layout-tst) holds each number once, a Word,
so there are no views to compare.

## Code, not tests

- `Key::name_with` (key.rs) takes a closure that splits a word into
  trytes; key.tst's `name` splits with `trytes`, the one split the
  crate's callers use. A closure is stage 3's.
- `Fs::with_reserve`, `Fs::with_inode` and `Fs::walk_path_with` take
  closures too: fs.tst and ops.tst open the reserve around a call, lend
  the cache slot, and ask a trait (`Search`, `Clock`) instead.
