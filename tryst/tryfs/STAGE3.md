# What stays for Tryst stage 3

crates/tryfs's tests are carried to the Tryst tree as `#[test]`
functions of the same name, or, for a `#[should_panic]` test, as a
`panic_*.tst` program that names it on a `// carries:` line. The tests
below are not carried, each with what it needs that Tryst does not have
yet. `tools/tryst-carried` (run by `make tryst-test`) fails when a Rust
test is neither carried nor listed here, so a test added to the Rust
crate is carried or listed in the same change.

A list entry is one line, `` - `name` ``, then what the test needs.

## A larger disk

Tryst has a heap, in a test image too, but the tests' store does not use
it yet: a MemStore is one of four fixed static disks of at most
`MAX_BLOCKS` (729) blocks (mem.tst), each block `BLOCK_WORDS` (6,561)
words, held twice over (the blocks and their undo). The
test below waits for a store that owns its blocks on the heap.

- `every_call_that_frees_space_fits_the_reserve_on_a_three_level_tree`
  (reserve_tests.rs): a 7,000-block disk, past a MemStore's 729, grown
  to a three-level tree with files of 400, 1,000 and full extents, then
  each call that frees space tried on a copy mounted afresh. A static
  disk that size, with its undo, is about 92 million words, which every
  test image would reserve; what it needs is a disk sized at run time,
  from the heap. It is the reserve's sizing, which
  include/layout.s and CONTEXT.md cite from the Rust run.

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
- `typed_views_equal_the_raw_constants` (written by
  crates/trystd/build.rs into the layout.rs it generates): the usize and
  Word views of include/layout.s's numbers equal the raw ones.
  layout.tst (tools/layout-tst) holds each number once, a Word, so there
  are no views to compare.

## Code, not tests

- `Key::name_with` (key.rs) takes a closure that splits a word into
  trytes; key.tst's `name` splits with `trytes`, the one split the
  crate's callers use.
- `Fs::with_reserve`, `Fs::with_inode` and `Fs::walk_path_with` take
  closures too: fs.tst and ops.tst open the reserve around a call, lend
  the cache slot, and ask a trait (`Search`, `Clock`) instead.
