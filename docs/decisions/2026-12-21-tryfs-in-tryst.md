# 2026-12-21 · tryfs in Tryst

**Why.** Tryst's stage 2 (generics, traits, `Option`, `Result`, `?`) is
proven by porting real code, and tryfs is the code the roadmap names for
it: a filesystem with a test suite, no heap in its core, and a checker
that says what is wrong.

**Decision.** `tryst/tryfs` is crates/tryfs in Tryst, a module to each
Rust module, with every Rust test carried as a Tryst test of the same
name or listed in `tryst/tryfs/STAGE3.md` with what it needs (a disk
sized at run time, binary data, a usize). `tools/tryst-carried`, run by
`make tryst-test`, fails when a Rust test is neither. The choices along
the way:

- The Rust crate stays, and stays what the file server and the host's
  disk tool build on, until its last Rust user moves; the two are kept
  in step by hand until then, and the carried tests hold the Tryst copy
  to the Rust's behaviour.
- `Bits` holds a block a trit, 27 to a word, where the Rust's holds a
  bit: a block's trit is 0 when it is out of the set and + when it is
  in, so union and intersection are the tritwise maximum and minimum,
  and counting a word's blocks or finding its lowest is one instruction
  each. Tryst has no binary integers to hold bits in.
- The tests' random generators are ternary (`Rand`, an LCG modulo 3^27,
  the word's own wrap, drawing from its high trits) where the Rust's are
  binary: a 64-bit LCG in bits.rs's model test and in tests.rs's
  a_mixed_workload_against_a_model, a xorshift in the sweeps' shuffle of
  probe orders, and xorshift64* in model_tests.rs. The draws differ; the
  kinds of call and the assertions that every kind was taken do not.
- Tryst has no debug-only assert, so the guards the Rust keeps to debug
  builds run in every build: put refusing an inline key, and `index`
  refusing a negative word, which here is Bits' assert on each block it
  turns into a word index. Bits is the file server's too, so it cannot
  move to Tryst with that assert on every block it looks up: that needs
  a cheaper guard or a language decision, which is the owner's.
- A MemStore is one of four fixed static disks of at most 729 blocks
  (`mem.tst`), not a heap's Vec, and notes which turn of `new` took its
  disk: a store whose disk a newer one took stops at its next write,
  load or flush. Its `word` is deliberately not checked, for speed (a
  check there cost about 40% more steps), so a slot loaded before the
  disk was taken still reads the newer store's block silently. (Until
  2026-12-23, "A MemStore owns its blocks".)
- The checker keeps what its walk finds in fixed tables, 6,561 rows of
  each kind, and stops, naming the limit, past them. Its messages are
  written as code points (`check::Text`), the same characters the Rust
  writes; which characters a name's `{:?}` writes as `\u{...}` comes
  from Rust's Unicode tables, in `escape.tst`, written by
  `tools/escape-tst.rs`.
- Four test images (five since 2026-12-23, with the reserve's sizing),
  run side by side by `make -j tryst-test`, so that
  none takes much longer than the sweeps: lib.tst's (every module's
  tests but these three), the sweeps' (sweeps_image.tst, tests.rs's two
  longest), the model test's (model_image.tst) and the power script's
  cuts (power_image.tst; its torn superblocks are lib.tst's). A
  panic ends a test image, so each `#[should_panic]` test is a
  `panic_*.tst` program that tools/tryst-panics runs. Each run's budget
  is in steps with about a fifth to spare, so a test that runs away
  fails.

**Left out.** consts.rs's two `#[should_panic]` tests of `index`, which
turns a Word into a usize, and build.rs's test of layout.rs's usize
views: Tryst has no usize, so there is nothing to convert.
`an_image_with_a_tryte_past_its_range_is_refused`: it reads the host's
disk image file, little-endian i16s, and Tryst has no binary data to
read one from, nor a MemStore an image file. The reserve's
sizing on a 7,000-block disk, past a MemStore's: it waits for a disk
sized at run time, the heap's (carried 2026-12-23, "A MemStore owns its
blocks"). The power tests that run the
Rust's script of ops are carried: the Rust holds the script's 25 images
and each state as a map of paths to contents, but each test reads only
the image before an op and the one after it, so here the images roll on
the disks a test keeps and two mounts are compared by walking both trees.

**Tests.** `make tryst-test`: the carried tests on the emulator, the
panic programs, and the carried-or-listed check.
