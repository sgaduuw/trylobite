# tryfs onto trynum's ternary types (#220, sub-issue of #210)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan stage by stage. Steps use checkbox (`- [ ]`) syntax for tracking. Tick a stage when its commit lands, and write any decision taken mid-flight back into this file.

**Goal:** `crates/tryfs` reads, computes and writes every word as a `trynum::Word`. Its subset baseline entries fall to zero, apart from recorded exceptions. Nothing it puts on a disk, in a message or across the ABI changes.

**Status:** approved by the owner, 2026-12-07, with the answers under "Owner's answers" at the end. Two pull requests: PR 1 is stages 1 to 7 (stage 6 dropped), PR 2 is stages 8 to 18. Stage 0 measures before either. Stages 0 to 7 are done (PR 1, awaiting review); PR 2 starts at stage 8.

**Closes:** #220. #208 only for its tryfs part (Q12). #218 stays as PR #229 closed it: tryfs gets no `debug` feature, so there is nothing more to guard (Q4).

**Spec:** issue #220 and its seven decisions; `docs/rust-subset.md`, "The integer rule" and `derive-debug`; `docs/superpowers/specs/2026-12-06-rust-subset-design.md`, "The migration"; the trynum plan, `docs/superpowers/plans/2026-12-06-trynum.md`.

## What the code is today

Read at `main` 3b2e3f4.

| Rule | Count | Where |
|---|---:|---|
| `int-binary` | 361 | 13 files: `fs.rs` 99, `ops.rs` 51, `data.rs` 37, `key.rs` 30, `check.rs` 25, `node.rs` 24, `tree.rs` 23, `bits.rs` 22, `inline.rs` 17, `extent.rs` 16, `store.rs` 11, `sum.rs` 5, `lib.rs` 1. `mem.rs` has 29 more, exempt (host only). |
| `fmt-macro` | 42 | `check.rs` |
| `alloc-other` | 23 | `check.rs` 15, `mem.rs` 8 |
| `derive-debug` | 8 | `fs.rs` 5, `extent.rs` 2, `key.rs` 1 |
| `dyn-trait` | 2 | `data.rs` |

Facts the issue does not state, which shape the stages:

- **Who implements `Store`.** fsd (`servers/fsd/src/win.rs`), the on-machine fsck (`sbin/fsck/main.rs`, its own `Disk`), and the host's `MemStore` (`crates/tryfs/src/mem.rs`, inside tryfs). The host tool (`tools/rust/tryfs`) uses `MemStore`.
- **`Store::word` cannot fail.** It returns a value, not a `Result`. On fsd and fsck every word comes from the `detrytus.lw` builtin, so it is in a word's range by construction. The one place a word can be out of range is the host: `MemStore::from_image` joins three little-endian `i16` "trytes" from a file, and a damaged file can hold an `i16` outside ±9,841.
- **Callers use far more than `Store`.** fsd calls about 35 `Fs` methods and reads `Inode`, `Time`, `Key`, `Item` and `Span`; the host tool uses most of the public API. Every changed signature reaches them.
- **The host tests are most of the work.** About 5,900 lines in `tests.rs`, `supers_tests.rs`, `reserve_tests.rs`, `data_tests.rs`, `inline_tests.rs`, `model_tests.rs` and `power.rs`, with about 1,100 calls into the API. They are exempt from the subset but must compile against each new signature.
- **CI does not run tryfs's host tests.** `.github/workflows/ci.yml` runs trystd's, trynum's, tryhttp's and the subset checker's. `tests/test_fs.py` only names `cargo test --features std`.
- **The build does not know trynum.** `tools/server.py` translates fsd from `crates=("fsd", "tryfs", "core")`, and `tests/test_server_build.py` pins that tuple. The Makefile's `FSD_SOURCES` lists `servers/fsd` and `crates/tryfs` only. Programs are fine: `tools/fs.py` finds every crate's IR from cargo's JSON, and its build digest covers all of `crates/`.
- **`dyn` in `data.rs` is deliberate.** Its comment says the `&mut dyn FnMut` keeps one body of `write_block_dyn` and `fill_block` in fsd's page-limited image, instead of one per fill closure. fsd has two fills (a write's copy from the caller, and an inline file's move to its block). Decision 5 must be measured against fsd's image and stack.
- **Three binary tricks for speed.** `inline::in_block` and `Fs::reserve` divide as `u32`, because an `i64` division was a long loop. `Word`'s `/` is the `wdiv` builtin now, so `Word` does the same job directly. `super_block` takes `seq & 1`, which `Word` has no operator for.
- **Names are `&[i32]` code points.** Not in the decisions. fsd keeps paths in a `[i32; PATH]` buffer on its stack.
- **fsck prints names with `{:?}`.** `check.rs` formats a name as `{shown:?}`, Rust's `Debug` for a string: quotes and escapes. "fsck's output stays byte-for-byte the same" includes that escaping.
- **No dependent has host tests.** No crate that depends on tryfs runs `cargo test` against tryfs types. So tryfs needs no `debug` feature: `#[cfg_attr(test, derive(Debug))]` serves its own tests (Q4).

## Global constraints

- **Behaviour is preserved.** The disk format, the sums, fsd's message layouts and the system call ABI do not change. A behaviour change is a bug. The only accepted differences are listed under "Accepted differences".
- **The host tool and fsd give the same answers on the same image.** Every stage proves it with the checks in "How each stage proves nothing changed".
- **The baseline only falls.** Run `uv run python tools/subset.py --update` in the stage that lowers a count. A caller's count may rise only where tryfs's new interface forces it, raised by hand with the reason in the pull request. None is expected: conversions (`Word::from_i64`, `to_i64`) name no binary type.
- **Callers convert at their edge and are not migrated.** fsd, `sbin/fsck` and the host tool keep their own integers. They convert where they call tryfs or implement `Store` (decision 1). One exception: fsd holds inode numbers as `Word` (stage 14).
- **No hidden slow paths.** `Word::wrapping_new` is about 256 instructions on detrytus. It must not appear in tryfs outside tests.
- **Repository rules.** AGENTS.md and the `standards:coding` skill. No em-dashes or double hyphens in prose; comments explain why. Judge each check by its own exit status, never through a pipe. Commits use Conventional Commits and end with the `Co-Authored-By` trailer the session gives. Never force-push. Never switch branches in the shared checkout; work in a worktree of your own.

## Patterns

Where the issue's decisions leave room, these are the choices, each with what was rejected.

1. **Two helpers carry every conversion between a word and an index.** In `consts.rs`: `index(w: Word) -> usize` and `word(i: usize) -> Word`. Each aborts on the impossible case (a negative or huge word as an index; an index past a word). They are used where a header length, a count or an item length becomes a position, and back.
   - Rejected: `.to_usize().unwrap()` at each of about 80 sites. Same effect, 80 places to read, and 80 abort branches in fsd's image instead of one inlined helper.
   - Rejected: mapping `None` to a value that later range checks reject. It hides the bug class #208 is about, and `ITEMS + usize::MAX` overflows.
   - Why an abort is safe: every node is verified (`node::verify`, or fsd's `fs_slot_verify`) before these accessors read it, and verify works on whole words. Stage 3's pins prove a damaged leaf is refused by verify, not reached by an accessor.
   - **Departure (Eelco, 2026-12-07, after stage 11):** the abort is a `debug_assert`; a release build converts with `as usize` (`index`) and `from_usize(..).unwrap_or(ZERO)` (`word`, whose `None` branch a 32-bit `usize` never reaches). The values come from nodes verify has already checked, and the base read them with `as usize`. `index`'s check cost fsd 6 points of its steps and 2,442 trytes at stage 10; `word`'s cost nothing. Host debug tests still abort on a bad value (two tests in `consts.rs`, seen not to panic before the asserts went in).
2. **Positions inside a block stay `usize`.** `Slot`, item positions, word offsets and lengths are index arithmetic, which the subset allows. Block numbers, inode numbers, sizes, times, sums, sequence numbers, keys and errors are `Word`.
   - Rejected: `Word` positions. Every `st.word(s, pos)` would convert back to an index.
3. **Layout constants are `Word` for values and `usize` for offsets** (refines decision 2, Q2). `crates/tryfs/src/consts.rs` holds, for the about 100 names tryfs uses, `pub const NODE_MAGIC: Word = Word::new(layout::NODE_MAGIC);` for values (magics, `E_*`, `K_*`, `T_*`, `RT_*` kinds, block counts) and `pub const N_COUNT: usize = layout::N_COUNT as usize;` for word offsets and sizes used as indices (`N_*`, `IT_*`, `IN_*`, `EX_*`, `DE_*`, `CH_*`, `SB_*`, `BLOCK_WORDS`, `KEY_MAX`, ...). The names stay as `layout` has them, so a module switches with one line: `use crate::consts::*;` instead of `use crate::layout::*;`. `tryfs::layout` stays, untouched, for callers.
   - Rejected: every constant a `Word`. `Word::to_usize` is not a `const fn`, so each index use would be a run-time check of a constant.
   - Rejected: generating `consts.rs` in `build.rs`. `trystd/build.rs` is shared and changes with trystd's migration (decision 2).
4. **The sum wraps explicitly.** `sum::step(s, w) = s.wrapping_add(s).wrapping_add(w)`. Both forms are the one balanced representative of `2s + w` modulo 3^27, so the result is identical to today's for every input. Two `wadd` builtins, no abort under `debug_assertions`.
   - Rejected: `s + s + w`. It aborts in a debug build at the first wrap, which is the algorithm working.
5. **Names are `&[Tryte]`** (Q7). A code point is a balanced digit of base 3^9, which is what a `Tryte` is. `Tryte` is an `i32` inside, so fsd's `[i32; PATH]` buffer becomes a `[Tryte; PATH]` of the same size on its stack. `Store::trytes` returns `[Tryte; 3]`.
   - Rejected: `Word` code points. Twice the stack for every path in fsd, whose stack budget `tools/server.py` checks.
   - Rejected: keeping `i32` with an exemption. The rule has no exemption for it, and the names are not binary.
6. **The binary tricks become `Word` arithmetic.** `in_block` and `reserve` divide with `Word`'s `/` (the `wdiv` builtin, one instruction). `super_block(seq)` keeps today's two's-complement parity: `let r = seq % TWO; if r < ZERO { r + TWO } else { r }`. That equals `seq & 1` for every word, negatives included; stage 4 pins it.
   - Rejected: a balanced-ternary parity. It is a different function, so it changes which block a superblock of a negative commit lives in.
7. **`bits.rs` becomes `B32` words with `usize` block indices** (Q6). Block numbers arrive as `Word` and convert once at each public method (`index`). The set count `n` and `len()` are `Word`. `B32` lacks two things `bits.rs` needs: a population count and a shift by a computed amount (its `shl` takes a `u32`, which bits.rs cannot name). Stage 5 adds `B32::count_ones(self) -> usize` and `B32::bit(i: usize) -> B32` (bit `i` set, 0 for `i >= 32`) to trynum.
   - Rejected: an `EXEMPT` entry for `bits.rs` as a binary bitmap. Smaller, but it contradicts the rule, which names `B32` for exactly this.
8. **`check.rs` returns `CheckError`** (decision 3). An enum, one variant per message today (about 35), each carrying its numbers as `Word` and a name as `Vec<Tryte>`. `describe<W: FnMut(&[u8])>(&self, out: &mut W)` writes the message. Numbers go through `Word::write_decimal`, which writes what `{}` writes for an `i64` today. A name goes through one escaper that writes what `{:?}` writes for a `String`: a quote, each `char` from `char::escape_debug` except that `'` passes unescaped (`str`'s `Debug` does not escape it), and a quote.
   - Rejected: keeping `String`s with a recorded exception. `fmt-macro` would stay at 42.
9. **Sorted `Vec`s replace `BTreeMap` and `BTreeSet`** (decision 4). The inode, extent and inline maps come from `records`, which are in key order and strictly increasing (a tree out of order fails `records` first), so they are pushed in order and looked up with `binary_search_by_key`. The other maps (`names`, `counts`, `subdirs`, `seen`) are built unordered, then sorted and searched. Output order does not change: every loop that reports walks inodes, extents or inline data in inode order, as the `BTreeMap`s did.
10. **`mem.rs` uses per-block `Vec`s** (decision 4). `dirty` and `checked` become `Vec<bool>` of the disk's size, `undo` a `Vec<Option<Vec<Word>>>`, and a `Vec<usize>` lists the dirty blocks so a flush does not scan the disk. `flush` sorts that list, as it sorts today.
    - Rejected: sorted `Vec`s of block numbers. The index is the block, so a flag per block is simpler and O(1).
11. **Migration shims, deleted at the end.** While one module is on `Word` and its caller is not, the caller converts through `crate::shim::{w, i}` (`w(i64) -> Word` aborting out of range; `i(Word) -> i64`). Stage 18 deletes `shim.rs`; the build then proves no use is left.
    - Rejected: one commit that flips every module. It would be an unreviewable diff of several thousand lines.
12. **Host tests use one helper for literals.** A test-only `fn w(v: i64) -> Word` in a shared test module, so `fs.bmap(ino, 3)` becomes `fs.bmap(ino, w(3))`. Tests import `crate::consts::*` like the code.
13. **`data.rs`'s `dyn FnMut` becomes a generic `F: FnMut(&mut S, Slot) -> Result<()>`** (decision 5). One more fsd page is acceptable (Q3). Stage 15 measures fsd's image pages (`FS_PAGES`) and deepest stack chain before and after, for the pull request. Stop and ask only if the stack outgrows its budget or more than one page is added.
14. **Errors are `Word`.** `pub type Error = Word;` and every `E_*` comes from `consts`. Callers turn one into an `i64` with `to_i64()` where they reply.

## Accepted differences

These change behaviour only on input that is already invalid, or never in practice. Each needs the owner's agreement (Q1, Q13).

- **A disk image file with a tryte outside ±9,841** is refused by `MemStore::from_image` with `E_IO`. Today it is joined into a word that may lie outside a word's range, and the image mounts or fails depending on where it lands.
- **An index out of range aborts** in fsd, fsck or the host tool, where today `as usize` would cut it to 32 bits. Only reachable through a bug, since verify refuses such nodes first.
- **`Fs::generation`** (in memory only, never on a disk) wraps at 3^27 instead of 2^64. It would take about 7.6 × 10^12 calls.

## How each stage proves nothing changed

Run the checks a stage names, each on its own, and judge each by its exit status.

- **H1, tryfs's host tests, both builds.** In `crates/tryfs`: `cargo test --release --features std`, then `cargo test --features std` (debug assertions on).
- **H2, the host tool writes the same image.** In the base worktree (stage 0) and in the stage's tree, run the same command script through each tree's host tool with `TRYFS_TIME=1767225600`: `tryfs new IMG 729`, then `tryfs batch IMG < script`. The script (stage 0) makes directories, a 2,000-entry directory, files across the inline and extent sizes, a boot record, removes, renames, `chmod`, `chown` and `utimes`. Then `cmp base.img stage.img` must exit 0.
- **H3, each tool reads the other's image.** The stage's host tool on `base.img`, and the base host tool on `stage.img`: `check` exits 0, and `info`, `ls` and `stat` print the same as on the image's own tool. `get` of every file gives the same trytes.
- **H4, the suite.** `uv run pytest -n auto --dist worksteal`. It runs fsd on images the host tool made, fsck inside the machine, and `tests/test_fs*.py`, `test_files*.py`, `test_fsck.py`.
- **H5, the subset.** `uv run python tools/subset.py` exits 0, after `--update` where counts fell.
- **H6, fsd's build.** `make kernel` succeeds. Note fsd's image size (`fs_end - V_USER`, from the symbols of an assembled `shell.s`) and its deepest stack chain (`tools.server.stack_depth` on the translation), against stage 0.
- **H7, Python.** `uv run ruff check tests tools` and `uv run ruff format --check tests tools`, for stages that touch Python.

## Stages

Each stage is one commit, and the suite passes after each. Sizes: S under 100 changed lines, M up to about 500, L more. Most of an L is host tests retyped.

### Stage 0: measure the base (no commit) [done 2026-12-07]

**Why first:** the performance gate compares matched builds, and the base must exist before code moves.

- [x] Make a base worktree at the branch point: `git worktree add --detach ../trylobite-220-base $(git merge-base HEAD origin/main)`. Run `make clean-rust` in it before removing it at the end.
- [x] In the base worktree, build and record:
  - `make BLOCKS=243` then `make benchmark`: the step count.
  - #201's three fsd workloads (harness below): steps for each.
  - fsd's image trytes and deepest stack chain (H6).
  - Wall time of H1's two runs.
  - The host tool binary, copied out, and `base.img` from H2's script. Keep the script beside it.
- [x] Write the numbers into "Measurements" below.

**Where stage 0 left things.** The base worktree (3b2e3f4) is removed again. What later stages compare against is in `~/.cache/trylobite-220-base/`, outside the repository:
- `tryfs-base`: the base host tool binary.
- `h2.py TOOL OUT.img`: H2's script (2,331 commands on a 729-block image, `TRYFS_TIME=1767225600`); `base.img` is its output. Two runs give the same bytes.
- `h3.py TOOL IMAGE`: H3's report (check, info, and ls, stat and get of every path); `base-h3.txt` is the base tool on `base.img`.
- `fsbench.py TREE OUTDIR` with `fsbench/fsbench.rs`: the workload harness. It builds a 729-block disk in TREE, adds `/many` (2,000 empty files) with TREE's host tool, and reports each workload's steps net of a boot on the same disk. Two runs gave the same counts. `bench-base/create.img` is the create run's disk; `base-create-ls.txt` its `/c` listing.

**The workload harness** (scratch, outside the tree, quoted in the pull request, as `docs/rust-subset.md`'s core measurement was; Q9). It must:
- run `detrytus run --no-jit --stats --seed 1958 --clock 1767225600` on one hart, as `tools/benchmark.py` does;
- use the same guest program sources and disk inputs in both trees, so only the kernel image and fsd differ;
- **create:** a guest program makes 2,000 empty files in one directory, fixed names; steps minus those of the same boot with a program that exits at once;
- **ls:** `ls` of a 2,000-entry directory the host tool made, output to a file;
- **lookups:** a guest program looks up 1,000 of those names, chosen with a fixed seed;
- report each count, and keep the resulting disk of the create run.

**Done when:** the table below is filled and the base artefacts are in the base worktree.

### Stage 1: ci: run tryfs's host tests (S, Q8) [done]

**Files:** `.github/workflows/ci.yml`.
- [x] Add two steps in the existing job, after trynum's: `cargo test --release --features std` and `cargo test --features std`, `working-directory: crates/tryfs`. Same job, so the required status does not change.
- [x] Run both locally first. If the debug run fails at the base, stop and report: it is an existing bug, not this migration's.

**Check:** H1. CI on the pull request runs the new steps. **Done when:** both pass at the base, locally and in CI.

### Stage 2: test: pin today's sums (S) [done]

**Files:** `crates/tryfs/src/sum.rs` (its tests).
- [x] Fixed sequences, including `WORD_MAX`, `-WORD_MAX` and long runs that wrap, with their exact sums as constants. Compute the constants with `tools/fs.py`'s `superblock_sum` loop (the Python model), not with `step` itself.
- [x] Seen to fail: change `step` to wrap once less, or to `3s + w`; the test goes red; restore.

**Check:** H1. **Done when:** the pins pass and were seen to fail.

### Stage 3: test: pin verify's decisions on damaged leaves (S) [done]

**Files:** `crates/tryfs/src/node.rs` (`length_tests`), `crates/tryfs/src/tests.rs`.
- [x] A table of damaged nodes, each with today's answer from `node::verify`: magic wrong; level −1 and 8; `N_USED` −1, `ROOM + 1`, 2^32 + 5; `N_COUNT` above `N_USED`, and 2^32 + 1; an item's key length `KEY_WORDS + 1`, 2^32 + 3, −1; value length `ROOM + 1`, 2^32 + 3; items ending short of and past `N_USED`; the sum off by one.
- [x] The same leaves through a mounted `MemStore` filesystem and `check::check`: an error comes back, never a panic.
- [x] Seen to fail: drop one condition from verify; restore.

**Check:** H1. **Done when:** every case is pinned and the mutation was seen red.

As landed: both tests are in `tests.rs` (they need `MemStore`). A leaf with `N_USED` of −1 is left unsealed: `seal` sums up to `N_USED`, and `ITEMS + (−1 as usize)` overflows under debug assertions (release wraps). Neither fsd nor the host tool seals a damaged node, so that is a test matter only. Widening verify's level check to `0..9` failed the table ("level 8"). Widening its `N_COUNT <= N_USED` check did not: the item walk refuses the same leaves, so verify's answer does not change.

### Stage 4: test: pin key order and word edges (S) [done]

**Files:** `crates/tryfs/src/key.rs`, `crates/tryfs/src/fs.rs` (tests).
- [x] `key::cmp` over keys whose words are `-WORD_MAX`, −1, 0, 1, `WORD_MAX`, and prefixes of each other; the longest name.
- [x] `trytes`, `pack` and `unpack` round trips at those edges, negative words included.
- [x] `super_block(seq)` for seq −3 to 3 and `±WORD_MAX`: today's `seq & 1`.
- [x] Seen to fail: swap the comparison in `cmp`; make `super_block` return `seq % 2`; restore.

**Check:** H1. **Done when:** pinned and seen red.

As landed: `keys_compare_at_a_words_edges` and `trytes_pack_and_unpack_at_the_edges` in key.rs (the longest name was already pinned by `the_longest_name_fits_a_key`; the round trip adds a longest name of negative trytes), and `parity_tests` in fs.rs. Swapping `cmp` failed three key tests; `seq % 2` failed the parity test on the negatives.

### Stage 5: feat(trynum): Word's decimal writer, and B32's count and bit (M) [done]

**Files:** `crates/trynum/src/word.rs`, `binary.rs`, `tests/rtrynum.rs`, `tests/test_trynum.py`.
- [x] `Word::write_decimal<W: FnMut(&[u8])>(self, out: &mut W)`: the digits into a 14-byte stack buffer with `Word`'s `/` and `%`, a leading `-` for a negative, then one call to `out`. `Word`'s range is symmetric, so negating never overflows.
- [x] `B32::count_ones(self) -> usize` and `B32::bit(i: usize) -> B32`, and the same on `B64` from the macro.
- [x] Host tests: `write_decimal` against `std::format!("{v}")` at 0, ±1, ±9, ±10, `Word::MIN`, `Word::MAX` and a seeded spread of values, in debug and release.
- [x] Guest: `tests/rtrynum.rs` prints values through `write_decimal`; `tests/test_trynum.py` compares with Python's `str`.
- [x] Seen to fail: drop the sign; break the zero case; restore.

**Check:** `cargo test` and `cargo test --release` in `crates/trynum`; `uv run pytest tests/test_trynum.py`; H5; H7. **Done when:** green, and nothing outside trynum changed.

As landed: rtrynum's own `Out::decimal` now calls `write_decimal`, so every word line of the guest test (about a hundred, edges included) holds it to Python's `str` on detrytus; a `decimal` line adds 0, ±1, ±9 and ±10, and `b32 bit 31`, `b32 bit 32` and `b32 count` cover the binary pair. The host test runs 10,000 seeded values. Seen red: the sign dropped (host and guest), the zero case broken (host), `count_zeros` for `count_ones` and an off-by-one width bound in `bit` (host). `bit` is `const fn`; `count_ones` returns `u32::count_ones() as usize`.

### Stage 6: dropped

The owner took the smaller option for Q4: tryfs gets no `debug` feature, so `tools/subset.py` has nothing new to guard. PR #229's trynum guard stays as it is.

### Stage 7: build: tryfs depends on trynum (S) [done]

**Files:** `crates/tryfs/Cargo.toml`, `crates/tryfs/Cargo.lock`, `servers/fsd/Cargo.lock`, `tools/rust/tryfs/Cargo.lock`, `tools/server.py`, `tests/test_server_build.py`, `Makefile`.
- [x] `[dependencies] trynum = { path = "../trynum" }`; `[dev-dependencies] trynum = { path = "../trynum", features = ["debug"] }`, so tryfs's own tests can `assert_eq!` on `Word`s, as `docs/rust-subset.md` shows. No `[features] debug` in tryfs (Q4).
- [x] `tools/server.py`: fsd's `crates=("fsd", "tryfs", "trynum", "core")`, so trynum's IR is cleaned, rebuilt and translated. Update the test's tuple.
- [x] Makefile: add `crates/trynum` to `FSD_SOURCES`.
- [x] Seen to fail: before the Makefile change, touching a file in `crates/trynum` leaves `make kernel` with nothing to do; after, it rebuilds `fsd-rust.s`.

**Check:** H1, H4, H5 (no count moves), H6 (no change expected), H7. **Done when:** green, and fsd's image and stack are as in stage 0.

As landed: before the Makefile change, `touch crates/trynum/src/word.rs` left `make -n kernel` with only `tools/room.py`; after it, `tools/server.py --server fsd` runs. fsd's image and stack are as in stage 0 (82,482 trytes, `FS_PAGES` 5; 9,570 of 29,508). H1 200 / 201 tests green; H4 2,324 passed, 1 skipped (a conditional skip that was already there); H2 and H3 byte-identical to stage 0. The existing `trynum_debug` guard catches `debug` under tryfs's `[dependencies]` (seen: exit 1, then restored), so Q4 needs no change to it.

### Stage 8: refactor(tryfs): the host store on per-block Vecs (S/M, pattern 10) [done]

**Files:** `crates/tryfs/src/mem.rs`.
- [x] Replace `HashMap`/`HashSet` as pattern 10. Words stay `i64` in this stage.
- [x] Measure H1's wall time against stage 0. If it is slower by more than 10%, stop and record an exception for `mem.rs` instead (decision 4 allows it).

**Check:** H1, H2, H3, H5 (`mem.rs` `alloc-other` 8 → 0). **Done when:** green and the time noted.

As landed: `undo` is a `Vec<Option<Vec<i64>>>`, `dirty` and `checked` `Vec<bool>`s, and one list, `kept`, holds the blocks `undo` holds: every change keeps its block before marking it dirty, so flush (the dirty ones among them, sorted) and discard (all of them) walk that list and never the disk. H1 release 10.9 s and debug 13.3 s against 12.1 s and 14.7 s at stage 0: faster, no exception needed. Seen red: discard not restoring (1 test), flush not clearing the undo (4). H2 and H3 hold; `mem.rs` `alloc-other` 8 to 0.

### Stage 9: refactor(tryfs): consts, Word errors and the shims (M) [done]

**Files:** new `crates/tryfs/src/consts.rs` and `crates/tryfs/src/shim.rs`; `lib.rs`; every tryfs module that names an `E_*`; the host tests; `servers/fsd/src/{lib,win}.rs`, `sbin/fsck/main.rs`, `tools/rust/tryfs/src/main.rs` where they read a tryfs error.
- [x] `consts.rs` as pattern 3, with a test that each `Word` constant equals `layout`'s value and each offset its `usize`.
- [x] `shim.rs` as pattern 11, `pub(crate)`. Moved to stage 10, its first user, and landed there.
- [x] `pub type Error = Word;`. Each module adds an explicit `use crate::consts::{E_IO, ...}`, which shadows the `layout` glob. Callers: `Err(tryfs::consts::E_IO)` in their `Store`, `e.to_i64()` where they reply or compare.

**Check:** H1, H2, H3, H4, H5 (`lib.rs` 1 → 0). **Done when:** green.

As landed: `consts.rs` has the 109 names tryfs uses (55 `Word` values, 54 `usize` offsets) and every other `E_` in layout as well, because fsd's own functions return `tryfs::Result`, so its errors became `Word`s with tryfs's: fsd and fsck import their `E_` names from `tryfs::consts` as tryfs's modules do. Where a kernel call's `i64` result becomes an error, `tryfs::Error::from_i64(r).unwrap_or(E_IO)` (a register holds a word, so the `E_IO` is never taken); where an `E_` is a process-number sentinel (`E_NOPROC` in fsd), it stays `layout`'s `i64`. The host tool names `tryfs::consts::E_*` at its five `Err` sites and `error_name` takes the error. `shim.rs` waits for stage 10, its first user. Seen red: the consts test with `N_COUNT` set from `N_USED`; `tests/test_files.py` with fsd's reply off by one. H1 201 / 202, H2 and H3 hold, H4 2,324 passed, H5: `lib.rs` 1 to 0 and fsck 29 to 26.
### Stage 10: refactor(tryfs): Store, node and sum speak Word (L, decision 1) [done]

**Files:** `store.rs`, `node.rs`, `sum.rs`, `mem.rs`; shims in `fs.rs`, `tree.rs`, `check.rs`, `data.rs`, `inline.rs`; `servers/fsd/src/win.rs` and `sys.rs`; `sbin/fsck/main.rs`; host tests.
- [x] `Store`: `load`, `zero`, `copy_to`, `forget` take a `Word` block; `word` returns and `set_word` takes a `Word`; `sum_words` returns one; `find` takes `&[Word]`; `set_seq` takes a `Word`. `trytes` stays for stage 11.
- [x] `node.rs` on consts, its accessors through `index` and `word` (pattern 1), `lengths_sound` on `Word`. `sum::step` as pattern 4.
- [x] `MemStore` holds `Word`s. `from_image` returns `Result<MemStore>` and refuses a tryte outside ±9,841 with `E_IO` (Q1). New test: an image file holding such a tryte gives `E_IO`, never a wrapped word. Seen to fail with a version that wraps.
- [x] fsd's `Windows` and fsck's `Disk`: `Word::from_i64(lw(..))`, aborting on `None` (Q1; fsd's became `from_i64_unchecked`, Q1's decision), and `to_i64()` going out. fsd's `sys::find` and `sys::sum` convert at their buffers.
- [x] Measure: H6, and the three workloads. Note the change in the table. If above 1%, run the attribution in stage 18 now, before stacking more on it.

**Check:** H1 to H6. **Done when:** green; `store.rs`, `node.rs`, `sum.rs` at 0 `int-binary`.

As landed (boot 3,347,572 steps, +9.8%; create +10.9%, ls +10.0%, lookups +7.7%, `make benchmark` +1.2%, in the table). The planned checked load cost about 19.5 more points and a sixth fsd page; Q1 records the decision. Attribution of what remains, by throwaway variants each removing one more check (create / ls / lookups, points of base): `index`'s range check 6.3 / 6.7 / 5.7 and 2,442 trytes; `word`'s 0 (on a 32-bit `usize` the compiler drops it); the shims' `w` 3.5 / 2.6 / 0.6 and 1,758 trytes, which stage 18 deletes; the rest 1.1 / 0.8 / 1.4, mostly trynum's `Word::partial_cmp`, not inlined at opt-level z. The hot spots are `tree::seek` and `node::child_for` (a per-function trace of the lookups against main rebuilt). Stage 18 measures what remains for Eelco to decide on. Departures: `Store::find` and `trytes` stay `i64` until stage 11, and `node.rs` keeps 6 `int-binary` (keys and `insert`'s value) until stages 11 and 13; the host tool's `read_trytes` refuses a file with a tryte past ±9,841, since `MemStore` now asserts each tryte (new test in `tests/test_fs.py`, seen red as that panic); a test helper `reseal` in `tests.rs` seals stage 3's damaged leaves as the old `sum_of` did, since `index` aborts on their `N_USED` of 2^32+6 (nothing outside tests seals a node read from disk); fsd and fsck return `Word` errors through `tryfs::Error`; `shim.rs` is in the subset baseline at 2 by hand until stage 18 deletes it. H1 202 / 203; H4 2,326 passed, 1 skipped.

### Stage 11: refactor(tryfs): keys and names (M/L, pattern 5) [done]

**Files:** `key.rs`, `store.rs` (`trytes`), `ops.rs` (name parameters only), shims where keys are built; fsd (`lib.rs` path buffer, `sys.rs` `trytes`); host tool name conversion; host tests.
- [x] `Key.w: [Word; KEY_WORDS]`, `Key::inode`, `extent`, `inline`, `dirent` take `Word`s, `dirent` a `&[Tryte]`. `cmp` on `Word`'s order. `pack`, `unpack`, `trytes` on `Word` and `Tryte`; `Store::trytes` returns `[Tryte; 3]`.
- [x] Every `&[i32]` name in `ops.rs` becomes `&[Tryte]`; `SLASH` and `DOT` are `Tryte` constants.
- [x] fsd's `[i32; PATH]` becomes `[Tryte; PATH]`, filled with `Tryte::new` from each tryte it extracts (one check per character).

**Check:** H1 to H6; stage 4's pins still pass unedited in meaning. **Done when:** green; `key.rs` at 0.

As landed: `key.rs` at 0, `store.rs` at 0, `node.rs` 6 to 2 (`insert`'s value, until stage 13), `ops.rs` 51 to 30. Callers that still hold an `i64` inode or block build keys through the shims (`ops`, `data`, `inline`, `check`, `fs`). `key::trytes` splits with `Word`'s trit shifts instead of an `i64` division loop. `Key` derives `Debug` under `cfg(test)` only, since `Word` has no `Debug` outside tests (moved forward from stage 18). The host tool's `cps` refuses a code point past a tryte with `E_INVAL`, where it used to pack a word wrongly (`tools/fs.py` already refused it; new test in `tests/test_fs.py`, seen red with a version that took the name). fsd's `sys::trytes` returns `[Tryte; 3]` with `Tryte::new` on each `tex` result (unrolled: `tex` takes its position as a constant), so `servers/fsd/src/sys.rs` rises 53 to 54 by hand for its three `as i32`; fsd's `lib.rs` falls 130 to 117. fsd: 88,491 trytes, `FS_PAGES` 5, stack 9,573: 82 trytes short of a sixth page. H1 202 / 203; H2 and H3 hold; H4 2,328 passed, 1 skipped.


### Between stages 11 and 12: index() and word() trust verified words (pattern 1's departure)

As landed: `index` and `word` as pattern 1's departure records; fsck's `Store::word` loads with `from_i64_unchecked` (Q1). The `reseal` test helper stays: in a debug build `index` still aborts on stage 3's leaf with `N_USED` 2^32+6. Against stage 0 (stage 11, measured from 561e498, in brackets): create +10.3% (+17.1%), ls +9.5% (+15.7%), lookups +7.0% (+13.0%), boot +4.3% (+10.1%), `make benchmark` +1.0%; fsd 86,097 trytes (88,491), `FS_PAGES` 5, stack 9,573. Stage 11's own cost, about 6 points over stage 10, is its shims at the key constructors and a `Tryte` check per name character. H1 202 / 205; H2 and H3 hold; H4 2,328 passed, 1 skipped. A page short, httpd sends its headers and no body: #233.

### Stage 12: refactor(tryfs): the block bit sets on B32 (S/M, pattern 7) [done]

**Files:** `bits.rs`, its call sites in `fs.rs` (shims), its tests.

**Check:** H1, H2, H3, H5, H6. **Done when:** green; `bits.rs` at 0.

As landed: `bits.rs` at 0 (22 before). Block numbers convert once per public method with `index`; `last_clear` walks with `b` one past the block it looks at, so that it stays a `usize` down to 0 (seen guarded: breaking its whole-word skip fails three reserve tests). `fs.rs`'s and `tree.rs`'s callers go through the shims until their stage. Before pattern 1's departure the shims' checks took fsd to 89,457 trytes and a sixth page; on top of it, 86,745 trytes, `FS_PAGES` 5, stack 9,573, and the httpd test passes. H1 202 / 205; H2 and H3 hold; H4 2,328 passed, 1 skipped.

### Stage 13: refactor(tryfs): extents and the tree (M) [done]

**Files:** `extent.rs`, `tree.rs` (`Item.value: [Word; VALUE_MAX]`, every `i64`), shims in `data.rs`, `inline.rs`, `fs.rs`, `ops.rs`, `check.rs`; callers that read `Item` or `Extent` (fsd, host tool); host tests.

**Check:** H1 to H5. **Done when:** green; `extent.rs`, `tree.rs` at 0.

As landed: `extent.rs` 16 to 0, `tree.rs` 17 to 0, `node.rs` 2 to 0, `check.rs` 23 to 21. `extent_ok` adds the last block with `checked_add`, so a start at a word's edge is refused rather than wrapped (new test, seen red: the plain sum overflows in a debug build and wraps into range in a release one). `check::Record.value` is a `Vec<Word>` and `Inode::from_words` takes `&[Word]`, so the checker and `read_inode` pass a leaf's words straight through. `Extent` derives `Debug` under `cfg(test)` only. fsd: 88,242 trytes, `FS_PAGES` 5, stack 9,693: 331 trytes short of a sixth page, about 1,500 up on stage 12; the likely cause, not yet measured, is the shims at the tree's calls into `fs.rs`, which stage 14 removes. Against stage 0: create +10.1%, ls +11.0%, lookups +8.4%, boot +5.0%, `make benchmark` +1.7%. The httpd test passes. H1 203 / 206; H2 and H3 hold; H4 2,328 passed, 1 skipped.

### Stage 14: refactor(tryfs): the filesystem core (L) [done]

**Files:** `fs.rs` (`Time`, `Inode`, `Root`, `Boot`, `Super`, `Head`, the caches, `alloc`, `cow`, `mount`, `commit`, `reserve`, `super_block` as pattern 6); remaining shims in modules that call it; fsd, fsck and the host tool where they read these types or call these methods; host tests.

**Check:** H1 to H6; stage 4's parity pin. **Done when:** green; `fs.rs` at 0 `int-binary`.

As landed, with stage 16 and stage 15's types folded in. `fs.rs`, `ops.rs`, `data.rs` and `inline.rs` all moved to `Word` in this commit, because `fs.rs`'s types (`Inode`, `Time`, block numbers) are what the other three pass around: moving `fs.rs` alone would have put shims, each a range check, at about 90 calls inside fsd's image, then taken them out again in stages 15 and 16, and retyped the host tests twice. Stage 15 keeps only the `dyn` change; stage 16 has nothing left. `int-binary`: `fs.rs` 96 to 0, `ops.rs` 30 to 0, `data.rs` 36 to 0, `inline.rs` 17 to 0, fsd's `lib.rs` 117 to 105. `fs.rs` also derives `Debug` under `cfg(test)` only (`derive-debug` 5 to 0). `check.rs` keeps its shims until stage 17.

A narrow exception to "callers convert at their edge", agreed 2026-12-08: fsd holds an inode number as a `Word` (`File.ino`, `cwd`, `resolve`, `busy`): every one comes from tryfs and goes back to it, so an `i64` there would cost a range check (`Word::new`) at each call. Its protocol words stay `i64`, converted with `to_i64()` where it replies, and the mode bit operations go through one helper, `without`, as `Word` has none. The host tool's `number` gives a `Word` and refuses one out of range as "not a number". sbin/fsck converts in its verbose line only.

The parity pin was seen red with `super_block` mapping a negative remainder to 0 (`-r` is an equivalent mutant: the remainder is -1, 0 or 1). fsd: 85,002 trytes, `FS_PAGES` 5, stack 10,077: 3,240 trytes down on stage 13, which confirms stage 13's guess that the shims caused its rise; 3,571 trytes short of a sixth page. Against stage 0: create +6.2%, ls +8.6%, lookups +6.4%, boot +10.1%, `make benchmark` 193,338,882 (+1.5%). The boot rise (5.0% at stage 13) is left for stage 18's attribution. The httpd test passes. H1 206 / 203; H2 and H3 hold; H4 2,328 passed, 1 skipped; H5 after `--update`.

### Stage 15: refactor(tryfs): file data and inline data, without dyn (M/L, decision 5) [done]

**Files:** `data.rs`, `inline.rs` (`in_block` as pattern 6); fsd's `write_at` and `read_at` callers; host tool; host tests.

Stage 14 moved these files' types to `Word`; this stage is the `dyn` change alone.

As landed: `write_block` is the body itself, `#[inline(never)]` and generic over its `fill`, and `fill_block` takes the fill by value. The bound is `FnOnce`, not pattern 13's `FnMut`: each path calls the fill once, so the `Option` wrapper and its "called once" `E_IO` branch went. `dyn-trait` 2 to 0. fsd, before (stage 14, rebuilt to confirm) and after: 85,002 to 87,714 trytes (+2,712, the body twice, one copy per fill), `FS_PAGES` 5 to 5, 859 trytes short of a sixth page; stack 10,077 to 10,077. Against stage 0: create +6.2%, ls +8.5%, lookups +6.4%, boot +10.1%, `make benchmark` +1.5%, all within 0.1% of stage 14. The httpd test passes. H1 206 / 203; H2 and H3 hold; H4 2,328 passed, 1 skipped; H5 after `--update`.
- [x] Measure fsd's image and stack (H6) before and after the `dyn` change, and record both in the table and the pull request. One more page is accepted (Q3); stop and ask if the stack passes its budget or a second page is needed.

**Check:** H1 to H6. **Done when:** green; `data.rs`, `inline.rs` at 0 `int-binary` and 0 `dyn-trait`.

### Stage 16: refactor(tryfs): the operations (M) [folded into stage 14]

**Files:** `ops.rs` (inode numbers, types, modes as `Word`), fsd's and the host tool's calls, host tests.

**Check:** H1 to H6. **Done when:** green; `ops.rs` at 0.

### Stage 17: refactor(tryfs): the checker without fmt or B-trees (L, decisions 3 and 4) [done]

**Files:** `check.rs`; `sbin/fsck/main.rs`; `tools/rust/tryfs/src/main.rs`; host tests that read messages (they map through a test helper that calls `describe` into a `String`).
- [x] First commit inside this stage's work (it may be its own commit, before the change): a host test per message, building each with today's `format!` text as the oracle and keeping those `format!` strings in the test. After the change, each variant's `describe` must give that text byte for byte.
- [x] Names in those tests include `"`, `'`, `\`, a control character, a combining mark first and in the middle, and an unpaired code point, compared with `std::format!("{:?}", s)` on the pinned toolchain.
- [x] `CheckError`, `describe` and the escaper as pattern 8; `Record.value: Vec<Word>`; sorted `Vec`s as pattern 9.
- [x] fsck writes each error with `describe` and a newline to standard output, where it now uses `println!("{b}")` and `println!("{why}")`. The host tool's `check` does the same.
- [x] An image made at the base (stage 0's `base.img`, and one with damage from stage 3) gives byte-identical `tryfs check` output from the base tool and this one.

**Check:** H1 to H5; `uv run pytest tests/test_fsck.py tests/test_fs.py`. **Done when:** green; `check.rs` at 0 `int-binary`, `fmt-macro`, `alloc-other`.

As landed, in one commit: the oracle tests (`check_tests.rs`) went in with the change rather than before it, since they need `CheckError` to name a case. Each keeps the old `format!` string and runs with numbers small, zero, negative and at a word's ends. `CheckError` has 45 variants, not about 35: one per distinct message. They were seen red on three mutants of `describe`: a changed word in one message, the single quote escaped, and `escape_default` for `escape_debug`. A tryte cannot reach a surrogate, so the "unpaired code point" case is a negative tryte, which no char is and the old `String` left out. `str`'s `Debug` matched `char::escape_debug` with `'` let through for every name tried, combining marks first and in the middle included.

The inodes, extents (one flat `Vec` of `(ino, end, len)`, grouped with `chunk_by`) and inline data are sorted `Vec`s searched with `binary_search_by`. The name and subdirectory counts are sorted `Vec<Word>`s counted with `partition_point`. `seen` is a `Vec<bool>` beside the inodes. Two sums that an `i64` could not overflow and a `Word` could keep the old answer at a word's ends with `checked_add` and `checked_sub`. These are a block count from a size within a block of the end, and an extent's start from a key end near the word's start.

fsck writes a finding through `describe` and its own `say`. For a failed mount that is not E_IO it still prints the error's description with `println!`, as before. The host tool joins the findings with newlines, as `join` did. `shim.rs` went here too: nothing used it once `check.rs` stopped, and a dead module warns on every build. `check.rs`: `int-binary` 21 to 0, `fmt-macro` 42 to 0, `alloc-other` 15 to 0. fsck's `fmt-macro`: 10 to 9.

`check` from the base tool and from this one is byte-identical, exit status and standard error included, on `base.img` and four damaged copies. One copy has two out-of-range modes set by the base tool's `chmod` (99999 and -7). One has superblock 0 flipped (damaged, and the boot record line), one has superblock 1 flipped, and one has both faults. fsd is unchanged: 87,714 trytes, `FS_PAGES` 5, stack 10,077. H1 208 / 205; H2 and H3 hold; H4 2,328 passed, 1 skipped; `tests/test_fsck.py` and `tests/test_fs.py` 104 passed; H5 after `--update`.

### Stage 18: Debug, shims gone, docs, and the gate (M) [done]

**Files:** `extent.rs`, `fs.rs`, `key.rs` (derives); `shim.rs` (deleted); `lib.rs` (crate docs: "a word is a `Word`"); `docs/rust-subset.md` (the Today column, and `mem.rs`'s exemption, still needed for its `i16` image bytes); `CONTEXT.md` (an entry: what moved, the patterns, the numbers); `tools/rust-subset-baseline.txt`.
- [x] Each `derive(Debug)` becomes `#[cfg_attr(test, derive(Debug))]` (Q4).
- [x] Delete `shim.rs` (done in stage 17); the build proves nothing used it. `grep -rn wrapping_new crates/tryfs/src` finds only tests.
- [x] `--update`; tryfs's entries are gone apart from `mem.rs`'s exempt file.
- [x] Measure everything stage 0 measured, on matched builds. If any regression is over 1%, attribute it (below).
- [x] H2 and H3 against the base. Run the create workload's disk through `tryfs check` (clean) and compare `ls` and `stat` JSON with the base's, times aside.

**Check:** H1 to H7. **Done when:** green, measured, and any regression over 1% explained.

As landed: the derives had already moved, stage by stage; the two plain ones left are in test-only modules (`power.rs`, `model_tests.rs`), and the baseline has no tryfs entry. The docs commit carries the crate doc, `docs/rust-subset.md`'s Today column and a `CONTEXT.md` entry.

The first measurement, after stage 17, had boot +10.06% and every workload over 1%. Five commits before the docs bring all of them under it, each measured on its own (figures in each commit):

1. C, `Word::cmp` and `partial_cmp` always inlined (Owner's answers).
2. `word_of` always inlined: every caller passes a constant, which an `i64` argument had let LLVM fold, and a `Word` one left as a call dividing through `ll$sdiv64`.
3. `lt`, `le`, `gt` and `ge` overridden on `wcmp`, always inlined (the C note). The boot trace put 143,937 of fsd's +176,568 steps in core's defaults for them, each a call joining both words.
4. `walk` compares a node's level once, not once per item: `here > Word::ZERO` is an opaque builtin call LLVM would not hoist, 38,394 steps of boot in one loop.
5. `node::verify` and `lengths_sound` spell out their bounds, and `Inode::is_dir` is `#[inline]`. In the lookups trace, a `Word` range's `contains` and core's `&Word` comparisons inside it stayed calls, 3,417 in 1,000 lookups, and `is_dir` was a call about 5,000 times. Mutants that loosen one bound of `verify` survive the damages table, since its later checks reject the same nodes; the bounds are the base's.

The attribution followed the steps below. The patched detrytus tags each instruction; a trace of the run is split into fsd's steps and the other processes' by which program's listing each run of user steps falls in (the other processes' counts are identical in both trees, which checks the split). The kernel's +34,120 steps in lookups are not attributed: it does not link trynum, and its digest cannot be compared across a tagged and a plain build.

What is left in 1,000 lookups, fsd at the base and now: limb joins 451,535 and 905,441 (+453,906), untagged moves around them +454,204, against `i64` compares and arithmetic that went (`icmp-br` -355,575, `bin` -152,601) and fewer splits, loads and builtin calls. Net fsd +148,905 (+0.58% of its steps). The largest function is `node::child_for`, +185,035: its key search was 472,502 steps of `i64` compares and is now `wcmp` calls (63,166) behind 315,830 steps of joins. That is the translator's cost, for detrytus#112, not a trynum or tryfs problem. One fsd cost is its own: `sys::trytes` builds each `Tryte` with `Tryte::new`, whose range check the opaque `tex` builtin keeps in the code (+109,683, 0.31% of lookups); an unchecked constructor in trynum would remove it, if wanted.

fsd ends at 87,354 trytes, 1,219 below a sixth page, so `test_httpd_streams_a_file_bigger_than_its_heap` stays at `P_PROG0 + 160`. H1 205 / 208; H2 and H3 hold; H4 2,328 passed, 1 skipped; H5 clean; H6 above; H7 not needed (no Python changed). The create workload's disk checks clean, and `ls` and `stat` of `/` and `/c` match the base's, times aside.

## Attributing a regression over 1%

Each `Word` operation is a detrytus builtin. The translator splits its result into two 32-bit limbs and joins them again around loads, stores and anything else that is not another builtin (sgaduuw/detrytus#112). In the kernel's boot that was 42,202 steps for the split after `lw` and 23,167 for the join before `sw`, with the method in #112's measurement comment. Moving 361 sites to `Word` may add more of it.

1. Build a scratch detrytus at the pinned commit (9772609) with #112's `patch.py` and `patch2.py` applied. They tag the code emitted for each `i64` instruction, `split_word` and `join_word`; the output is otherwise unchanged.
2. Build the base and the stage's fsd with it (`DETRYTUS=` names the binary), and run each workload with `--trace --no-jit`.
3. Map each traced pc to its tag through the listing, and sum steps per tag: split, join, builtin calls, `i64` compares, the rest.
4. If the growth is in split, join and the code around builtins, it is the translator's. Do not work around it inside tryfs. Draft a comment for #112 with the before and after table, for the owner to post.
5. If the growth is elsewhere (an `index` check in a hot loop, a monomorphised copy, an extra load), fix it in tryfs and measure again.

`sherlock-112` was looking at #112 in this session; ask the coordinator before running the patches twice.

## Risks

| Risk | Where | What catches it |
|---|---|---|
| A sum differs | `sum.rs` | Stage 2's pins; H2's byte-identical image; fsd verifying host-made images in H4 (fsd sums in assembly, `fs_sum.s`, which does not change) |
| The sum aborts in a debug build | `sum.rs` | Pattern 4; H1's debug run (stage 1 puts it in CI) |
| Key order changes | `key.rs`, `node.rs` | Stage 4; H2; fsd's `fs_find.s` searching host-made leaves in H4 |
| A truncation moves instead of going | node accessors, fsd's edge | Pattern 1 aborts; stage 3's pins; stage 10's `E_IO` test |
| On-disk format changes | any | H2 `cmp`, H3 cross-reading, stage 17's base image |
| fsd's message layout changes | fsd's edge | fsd keeps its own `i64`s; H4 drives every fsd call |
| The ABI changes | fsd `extern` blocks | Untouched; `Word` is `#[repr(transparent)]` and never crosses an `extern` here |
| fsd's image or stack outgrows its pages | stages 7, 10, 15 | H6 against stage 0; `tools/server.py` refuses a stack over budget |
| fsck output changes | `check.rs` | Stage 17's per-variant tests against the old `format!` text; `{:?}` escaping compared with `format!` |
| Steps over 1% | translator limbs | Measured at stages 10 and 18; attribution above |
| Host tests become slow | `mem.rs` | Stage 8's timing |

## Measurements

Filled in by stage 0, then by stages 10, 15 and 18.

| | base | stage 10 | stage 15 | stage 18 |
|---|---:|---:|---:|---:|
| `make benchmark`, steps | 190,462,168 | 192,791,893 | 193,314,625 | 190,867,983 |
| Create 2,000 entries, steps (net of a 3,049,481-step boot) | 183,664,404 | 203,592,077 | 195,070,004 | 179,285,681 |
| `ls` of them, steps | 175,386,006 | 192,991,544 | 190,314,616 | 175,169,797 |
| 1,000 random lookups, steps | 35,283,620 | 38,013,815 | 37,533,984 | 35,460,040 |
| fsd image, trytes (`FS_PAGES`) | 82,482 (5) | 86,955 (5) | 87,714 (5) | 87,354 (5) |
| fsd deepest stack chain, trytes (budget 29,508) | 9,570 | 9,570 | 10,077 | 9,681 |
| H1 tests, release / debug, seconds (cargo's own time, build excluded) | 12.1 / 14.7 | 15.3 / 20.8 | 15.4 / 21.1 | 15.4 / 21.1 |

Base: 3b2e3f4, detrytus 9772609, `--no-jit` for the workloads. The base H1 debug run passes (195 tests; 194 in release). fsd's image has 6,091 trytes to spare before a sixth page (`FS_PAGES` is 1 + the pages past the first 9,841 trytes). AGENTS.md's and docs/filesystem.md's "`FS_PAGES` (6)" were stale; it is 5 at the base, and PR 1 corrects both.

## Owner's answers (2026-12-07)

The plan follows these answers; the Q numbers are the ones the stages refer to.

- **Q1, the `E_IO` edge:** the default. `MemStore::from_image` refuses a tryte outside ±9,841 with `E_IO`; fsd and fsck use `Word::from_i64` and abort on the impossible `None`. A trynum load from memory is for later, if stage 10 shows the check costs. **Decided at stage 10 (Eelco, 2026-12-07):** it did (about 19.5% of base steps, 9,120 trytes and a sixth fsd page, which failed `test_httpd_streams_a_file_bigger_than_its_heap`). trynum gains `unsafe fn Word::from_i64_unchecked`, range checked by a `debug_assert`; fsd's `Store::word` and `sum_words` use it, each with a `SAFETY` line, and nothing else does. fsck's `Store::word` uses it too (Eelco, 2026-12-07: the same `lw` argument holds); `MemStore::from_image` keeps its `E_IO` check.
- **Q2, layout constants:** `Word` for values, `usize` for offsets (pattern 3).
- **Q3, `dyn` to generics:** go generic even if it costs one more fsd page. Record the measured pages and stack depth in the pull request.
- **C, `Word`'s comparisons inlined (Eelco, 2026-12-08, from stage 18's figure):** trynum's `Word::cmp` and `partial_cmp` are `#[inline(always)]`, in this pull request, as their own commit before stage 18's measurement. At fsd's opt-level z the plain `#[inline]` left each comparison a call. Against base, from HEAD 99ba2fa to the variant: create +6.21% to +0.19%, ls +8.51% to +2.32%, lookups +6.38% to +1.53%, boot +10.06% to +6.13%, `make benchmark` +1.47% to +1.17%. fsd 87,714 to 87,963 trytes (+249), `FS_PAGES` 5, stack 10,077 both. The kernel's and ipd's translations are byte-identical (neither links trynum), and so are the fsck and rtrynum programs (3 and 2 pages), already inlined at their opt-level. **Then `lt`, `le`, `gt` and `ge` (Eelco, 2026-12-08, from stage 18's boot trace):** core's defaults for those four stayed a call per crate, each joining both words from their limbs, and took 143,937 of fsd's +176,568 boot steps. Word overrides them on `wcmp`, `#[inline(always)]`, held to `cmp` by `comparisons_agree_with_cmp_at_the_edges` (seen failing with `le` as `< 0`). Against base, from HEAD 146ada5 to the variant: boot +5.67% to +2.35%, create −1.02% to −2.31%, ls +1.05% to +0.03%, lookups +1.52% to +1.69%, `make benchmark` +0.45% to +0.26%. fsd 87,393 to 87,675 trytes (+282, 898 below a sixth page), stack 10,077 to 10,053. The kernel, ipd, fsck and rtrynum are byte-identical.
- **Ruling 5 stays: ternary first (Eelco, 2026-12-08, from stage 18's boot trace).** trynum's ruling 5 (`Ord` from `wcmp` on detrytus) keeps `Word` on the machine's ternary operations, and that is its reason; reasonable costs are accepted for it. Plain `i64` comparisons were measured (boot +0.35% against base) and turned down: they make the order the translator's binary limb compare, which trynum exists to avoid. The ruling's cost claim, "the machine's `cmp` (plus a `band`)", does not hold under today's translator. Each operand is joined from its two 32-bit limbs first (9 instructions), and the builtin is an opaque `extern` call, so LLVM cannot hoist or merge a comparison as it did an `i64` one (`#[ffi_const]`, which would let it, is not on the stable toolchain). tryfs hoists a hot comparison by hand where it matters (stage 18); the joins are a translator cost, detrytus#112's, not trynum's.
- **Q4, tryfs's `debug` feature:** none. `#[cfg_attr(test, derive(Debug))]`, no feature, no new guard; stage 6 dropped. PR #229's trynum guard stays.
- **Q5:** no `Tryte::write_decimal`.
- **Q6, `bits.rs`:** `B32`, with trynum's `count_ones` and `bit` (pattern 7).
- **Q7:** names are `&[Tryte]` (pattern 5).
- **Q8:** tryfs's host tests run in CI, release and debug (stage 1).
- **Q9:** no answer, so the default: a throwaway harness, quoted in the pull request.
- **Q10:** no image fixture; the base worktree does the check once.
- **Q11:** two pull requests. PR 1: stages 1 to 7. PR 2: stages 8 to 18.
- **Q12:** this work closes #208's tryfs part only; the pull request says what stays for fsd's migration.
- **Q13:** all three accepted differences are agreed.

## Size

18 stages: stage 0 measures, stages 1 to 5 and 7 to 18 are one commit each, stage 6 is dropped. Small: 1 to 4, 7 to 9, 12. Medium: 5, 11, 13, 16, 18. Large: 10 (the `Store` boundary through all three implementations), 14 (`fs.rs` and its callers), 15 (data, if the generic measurement holds) and 17 (the checker and fsck's output). Most of each large diff is the host tests retyped. Expect three to five thousand changed lines in all.
