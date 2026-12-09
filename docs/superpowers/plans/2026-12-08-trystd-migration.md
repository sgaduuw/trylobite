# trystd and the small libraries onto trynum (#221, migration step 2)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `crates/trystd`, `tryhttp`, `tryssh`, `trysvc` and `trycrypto` move onto `trynum`. Programs get a printing API without `core::fmt`: the typed writer with `say!`/`sayln!` on top. `crates/trystd/build.rs` emits typed layout constants, so `tryfs::consts` folds away. The libraries' baseline entries fall to zero, except the recorded exceptions below.

**Issue:** #221 (sub-issue of #210). The programs that use all this move in #223, so this step adds the new API beside the old one and removes nothing programs still call.

**Spec and precedent:**
- `docs/superpowers/specs/2026-12-06-rust-subset-design.md`.
- `docs/rust-subset.md`.
- `docs/superpowers/plans/2026-12-06-tryfs-migration.md`, #220's plan. Its patterns and the owner's answers there are this plan's defaults:
  - `Word` for values, `usize` for indices;
  - `Word::from_i64_unchecked` for trusted `lw` loads, with a `SAFETY` line;
  - `#[cfg_attr(test, derive(Debug))]`, with no feature;
  - ternary first: `Word`'s order comes from `wcmp`;
  - comparisons always inlined.

## Owner's decisions (2026-12-08)

- **Printing: option 2 with option 1's sugar.** A typed writer: a sink with `emit(piece)`, where each piece writes itself, and formats are typed values, not format strings. On top sit two sequencing macros, `say!` and `sayln!`, which only expand to `emit` calls.
- **Names: `say!` and `sayln!`.** They pair like `print!`/`println!` but are new names, so nobody mistakes them for std's.

## What exists today (and changes the shape)

`trystd` already has a builder without `core::fmt`: `io::Line`, used 202 times across 54 programs (`Line::new().str("wc: ").str(name).error(&e).eprint()`). It was built because `core::fmt` costs about 6,000 trytes per program and about 1,000 steps per number.
- It already holds the writing half of option 2: a fixed 512-byte buffer on the stack, written in one go.
- What it lacks:
  - typed pieces (`num` takes an `i64`);
  - ternary formats;
  - a trait other types can implement;
  - the macros.

So this plan **grows `Line` into the sink** rather than adding a second API. The existing methods stay as thin wrappers over `emit` while #223 moves callers.

## Global Constraints

- **Behaviour.** The ABI, the message layouts, the on-disk format and program output don't change: every byte the suite asserts stays the same.
- **The baseline only falls.**
  - The libraries go to zero except the exceptions listed under Rulings.
  - A program's entries may rise only where an interface change forces a conversion at its edge, raised by hand with the reason in the PR. Keep that rare: prefer adding the typed API beside the old one.
- **Performance.** `make benchmark` (the current base is 190,867,983 steps after #220) and the size of the small `bin/` programs (pages, as the `Line` comment explains) are measured before and after on matched builds. A regression over 1%, or a program growing into another page, is explained or fixed.
- **Repository rules.** No em-dashes or double hyphens in prose; comments explain why. Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Never force-push; merge main into the branch when it moves.

## Rulings (plan-level; for the owner's review)

1. **`Line` becomes the sink.**
   - `pub trait Piece { fn emit_to(&self, line: &mut Line); }`, implemented for `&str`, `&[u8]`, `Word`, `Tryte`, `Trit`, `B32` (as decimal) and the format values.
   - `Line::emit<P: Piece>(&mut self, p: P) -> &mut Line`.
   - `print`, `eprint`, `println` and `eprintln` stay as they are.
   - The existing `str`, `bytes`, `byte`, `str_left`, `num`, `num_right`, `millis` and `error` stay as wrappers. `num(i64)` and `num_right` keep their signatures until #223, then go.
   - Overflow past `LINE_MAX` is dropped, as today.
2. **Formats are typed values** in `trystd::io::fmt2` (or a better name the implementer proposes; not `fmt`, which would shadow core's in readers' minds):
   - **Fields:** `Pad0(piece, width)` (zeros on the left, for numbers), `Right(piece, width)` and `Left(piece, width)` (spaces).
   - **Ternary:** `Tern(word)` writes balanced-ternary digits with `+0-`, no leading zeros, `0` for zero. `Hept(word)` writes balanced base 27, three trits a digit, in the owner's alphabet (2026-12-08): digit values −13..+13, written `0` for 0, `1`..`9` for +1..+9, `A B C D` for +10..+13, `Z Y X W V U T S R` for −1..−9 and `Q P N M` for −10..−13. Negatives count back from `Z`, so negating a word mirrors every digit (`1`↔`Z`, `D`↔`M`). `I`, `L` and `O` are skipped as too like `1` and `0`. No sign, no leading zeros, `0` for zero: 13 is `D`, −13 is `M`, 14 is `1M`, `Word::MAX` is `DDDDDDDDD`, `Word::MIN` is `MMMMMMMMM`. The alphabet is defined once, in `trynum`, as a 27-byte table indexed by digit value + 13.
   - **Binary, only on binary types:** `Hex(b32)`, `Oct(b32)` (the one `{:03o}` today is a file mode). There is no `Hex` of a `Word`; the types keep binary radices off ternary values.
   - **Time:** `Millis(duration)` replaces `Line::millis`.
   - The digit writers for `Tern` and `Hept` go into `trynum` beside `Word::write_decimal` (`write_tern`, `write_hept`), since the type owns how it is spelled.
3. **`say!` and `sayln!`** are `macro_rules`:
   - `say!(line; a, b, c)` expands to `line.emit(a).emit(b).emit(c)`.
   - The forms without `line;` write a fresh `Line` to standard output: `say!(a, b)` and `sayln!(a, b)`.
   - `esay!` and `esayln!` do the same for standard error.
   - The macros add nothing else, so every call site can be written as plain `emit` calls, and the subset compiler needs only simple `macro_rules`.
4. **The old `print!`, `println!`, `eprint!`, `eprintln!` and `trystd::io::Write::write_fmt` stay until #223 has moved every caller.** Their `core::fmt` plumbing is a recorded transitional exception (`core-fmt`, `fmt-macro`) in `io.rs` and `lib.rs`, with the reason "removed with the last caller in #223". #223's plan ends by deleting them, and the exception with them.
5. **Typed layout constants from `build.rs`.**
   - For every constant, `build.rs` writes the raw `i64`/`i32` as today, plus two typed views:
     - `layout::word::NAME: Word`, for every constant, since every one is in a word's range; checked by the generator, failing the build otherwise;
     - `layout::index::NAME: usize`, for those that are non-negative and fit 32 bits.
   - A module picks the view it means: `use crate::layout::word::*` for values, `layout::index::N_COUNT` for offsets.
   - `tryfs::consts`'s two macros and lists go. Its `index()` and `word()` helpers stay, and move to `trynum` if `trystd` needs them too.
   - The kernel, fsd and ipd keep reading the raw `i64` constants until their own migrations.
6. **The program-facing API: typed additions, old signatures kept until #223.**
   - Process IDs: `process::id`, `Child::id`.
   - Thread IDs: `Thread::id`.
   - Seconds: `os::Info::time`, `SystemTime::unix_seconds`.
   - File sizes and positions: `Metadata::len`, `seek`.
   - Byte counts returned by `read`/`write` stay `usize` (indices into a buffer).

   Where a function returns a binary integer today, add the `Word` form beside it under a clear name, or change it if it has no callers outside the libraries. The old form goes in #223. Times that need more than a word (the 54-trit clock) are `DWord`. `Duration` keeps std's shape (`as_secs`, `subsec_nanos`) with `Word` and `DWord` inside.
7. **`Arc` is a recorded exception** (`alloc-other`) in `trystd::sync` and `thread`, and in `tryssh::transport`. Replacing it would mean hand-written reference counting with `unsafe`, and the subset's anti-goal forbids rules that push code towards more `unsafe`. `docs/rust-subset.md` lists `Arc` as allowed, under limits. **Agreed by the owner (2026-12-08).**
8. **The thread start trampoline loses its `dyn`.** `thread::spawn` boxes `Box<dyn FnOnce()>` to cross the raw start pointer. A generic trampoline (`extern "C" fn start<F: FnOnce()>(arg: *mut u8)`, monomorphised per closure, given the boxed `F` as the argument) does the same with no trait object.
9. **`build.rs` is host-only.** Its `int-binary` is already exempt. Its 4 `alloc-other` (a `HashMap`) become a `Vec` of pairs: the script reads one file once, so speed doesn't matter.
10. **`io::Error`'s and `PoisonError`'s `Debug` go,** with the `unwrap()` calls that need them:
    - `thread.rs`'s `LOCK.lock().unwrap()` becomes explicit handling: a poisoned lock aborts with a message.
    - `io::Error` keeps `kind()` and its non-`fmt` description.
    - `io::ErrorKind`'s derive becomes `cfg_attr(test)`.
    - Check every caller in `bin/`, `sbin/` and `tests/` for `unwrap()` and `expect()` on these types first. Those callers get explicit handling here, not in #223, or the build breaks.

## Review Focus

1. **Output is byte-for-byte unchanged.** Every `Line` wrapper writes exactly what it wrote before. Each new format value writes what the format-string form it replaces wrote (`{:02}`, `{:>5}`, `{:<16}`, `{:03o}`, `{}` of a negative number). Test each against the old function's output, computed at the base commit and pinned. (Task 1.)
2. **Ternary spellings at the edges.** `Tern` and `Hept` of `0`, `±1`, `±13`, `±14`, `Word::MAX`, `Word::MIN` and `±9,841` (expected: `0`, `1`/`Z`, `D`/`M`, `1M`/`ZD`, `DDDDDDDDD`, `MMMMMMMMM`, `DDD`/`MMM` for ±9,841), and negation mirrors every digit. Both must round-trip: a parser in the test reads the text back to the same `Word`. `Hept`'s alphabet is documented in one place. (Task 1.)
3. **Programs stay in their pages.** The small `bin/` programs that `Line` keeps under half a page must not grow into another page from the trait's monomorphisation. Report each program's size before and after for the ten smallest, and any program that changes page count. (Task 1 and Task 5.)
4. **Typed constants agree with the raw ones.** Every `layout::word::NAME` equals `Word::new(layout::NAME)`, and every `layout::index::NAME` equals `layout::NAME as usize`. The generator refuses a constant outside a word's range. Folding `tryfs::consts` changes no `tryfs` behaviour: #220's H1 to H3 checks still hold. (Task 2.)
5. **No caller breaks on a removed `Debug`.** Before the `Debug` impls go, find every `unwrap()`/`expect()`/`{:?}` on `io::Error`, `io::ErrorKind` or `PoisonError` across the tree, and handle each. The full suite proves it. (Task 4.)

---

### Task 1: printing: pieces, formats, `say!`

**Files:**
- `crates/trynum/src/word.rs` (`write_tern`, `write_hept`; tests).
- `crates/trystd/src/io.rs` (`Piece`, `Line::emit`, the wrappers kept).
- A new `crates/trystd/src/io/` module, or a section, for the format values.
- `crates/trystd/src/lib.rs` (`say!`, `sayln!`, `esay!`, `esayln!`, exported).
- Tests in both crates, and a guest test (`tests/rsay.rs` with `tests/test_say.py`) that checks every piece and format on detrytus against Python.

- [ ] **Step 1: Pin today's output.** At the base commit, add tests recording what `Line::num`, `num_right`, `str_left`, `millis` and `error` write for edge inputs, and what `{:02}`, `{:06}`, `{:>5}`, `{:<16}` and `{:03o}` write through `format!` for the same inputs, in host tests. Commit these separately, passing on the old code.
- [ ] **Step 2: Write the failing tests.**
  - Each `Piece` and format value matches the pinned output.
  - `Tern` and `Hept` round-trip at the edges (Review Focus 2).
  - The macros expand to the same bytes as the plain `emit` chain.
  - The guest test passes on detrytus.
- [ ] **Step 3: Implement.** Rulings 1 to 3.
- [ ] **Step 4: Measure sizes and the benchmark** (Review Focus 3).
- [ ] **Step 5: Commit:** `trystd: pieces, formats and say!/sayln!, without core::fmt (#221)`.

### Task 2: typed layout constants

**Files:** `crates/trystd/build.rs` (ruling 5, ruling 9), `crates/tryfs/src/consts.rs` (fold) and the `tryfs` modules that use it, and tests.

- [ ] **Step 1: Write the failing test** for Review Focus 4: a host test in `trystd`, or a build-time check, that the typed views equal the raw constants for every name.
- [ ] **Step 2: Implement the views.** Move `tryfs` onto them, deleting the two macros and their lists.
- [ ] **Step 3: Run the checks.** #220's H1 (tryfs host tests, both builds) and H2/H3 (the host tool writes and reads the same image as at the base) still hold. `make kernel` builds fsd, and its image size is unchanged or reported.
- [ ] **Step 4: Commit:** `build: typed layout constants; tryfs::consts folds away (#221)`.

### Task 3: `trystd`'s internals

**Files:** `crates/trystd/src/*.rs`, excluding the printing done in Task 1.
- 486 `int-binary` go to `Word`/`usize`/`B32`, with ruling 6 for the program-facing API.
- 64 `unsafe-no-safety`: a `SAFETY` comment on each, saying why it is sound. Most are system-call wrappers.
- 2 `dyn-trait` (ruling 8).
- `alloc-other`: ruling 7 exceptions recorded.

- [x] **Step 1: Pin today's behaviour.** Wherever an integer's meaning matters (times, the clock join `(high << 32) | low`, process IDs, file sizes), add host or guest tests recording today's results at the edges, before changing anything. As landed: `tests/redges.rs` with `tests/test_trystd_edges.py` (792bc08); `tests/rtime.rs` already pinned the ticks past +H27. Seeking to 2^31 gives an unnamed error today, since fsd's reply is cut to an `i32` (owner's answer 6, as corrected); pinned as it is.
- [ ] **Step 2: Migrate module by module.** The order is: `sys`, `heap`, `random`, `time`, `os`, `env`, `users`, `fs`, `net`, `process`, `signal`, `sync`, `thread`, `console`. Run `trystd`'s host tests and the guest tests that use each module (`tests/rstd.rs` and others) as each module lands. 2a, as landed (2026-12-09, owner's answer 8): `sys`, `heap`, `random`, `time`, `os`, `env` and `users`, as `_w` twins beside the old forms and SAFETY lines, every program the same size as at 7c74b9e. `tests/redges.rs` pins each twin. Each pin was seen failing on a broken twin, with two exceptions found in review: the first KEEP_ID pin could not tell KEEP_ID from root's 0 (it now makes the real and effective ids differ first, and fails when None sets 0), and `cred_w` at 2^31 never failed, since the kernel already refuses the negative number it would be cut to. `env` and `heap` show no binary integer at their interface; `State::from_raw` has no caller outside the library and `Instant` shows no binary integer, so both wait for #223. 2b: `fs` onward.
- [ ] **Step 3: Lower the baseline.** Record the exceptions in `docs/rust-subset.md`. Any program entry that rose because of an interface change is raised by hand, with the reason.
- [ ] **Step 4: Commit,** one commit per module group.

### Task 4: `Debug` and the `unwrap()`s

**Files:** `trystd`'s `io.rs`, `sync.rs`, `thread.rs`, the `derive(Debug)` sites (39) moved to `cfg_attr(test)`, and the callers across `bin/`, `sbin/` and `tests/` found by Review Focus 5.

- [ ] **Step 1: Search, and write tests.** List every use of `Debug` on these types in the tree (`git grep` for `unwrap()`/`expect(`/`{:?}` on them; compile with the impls removed to find the rest). Write a test for the poisoned-lock path's new message.
- [ ] **Step 2: Implement ruling 10.**
- [ ] **Step 3: Run the full suite.**
- [ ] **Step 4: Commit:** `trystd: Debug only in test builds; no unwrap needs it (#221)`.

As landed in 2b (2026-12-09): the 39 derives are `cfg_attr(test)`, and `io::Error`'s and `PoisonError`'s own impls `cfg(test)`. Building every program without them found seven callers: `rthreads` and `httpd` (lock `unwrap`s become `unwrap_or_else(PoisonError::into_inner)`; a failed join writes a message and exits 1) and five test programs (`rstd`, `renv`, `rsig`, `rclock`, `ntpsd`). The test programs print what `{:?}` printed through `io::Line`, so no `fmt-macro` is added; `rstd`'s process state uses `State::name` ("run", as ps shows it), and `tests/test_trystd.py` expects that. `thread.rs`'s two `LOOSE.lock().unwrap()` become `poisoned()`, which writes a message and aborts. Its test cannot be written: `Mutex::lock` never returns `Err` (a panic ends the program), so the path cannot run. The message goes through `stderr().write_all`, since `io::Line` cost each thread-using program 16 to 232 trytes more (httpd the most).

### Task 5: the small libraries, docs, gates

**Files:**
- `tryhttp` (`int-binary` 35, `core-fmt` 8, `fmt-macro` 8, `derive-debug` 7). Its formatting moves to pieces; HTTP's numbers stay `usize` or `Word` as fits.
- `tryssh` (`int-binary` 42; `alloc-other` 6, the `Arc` exception from ruling 7). SSH's wire integers are binary by nature, so `B32`, and the `trycrypto` boundary stays.
- `trysvc` (1).
- `trycrypto` (`fmt-macro` 1).
- `docs/rust-subset.md`: the new printing API, the Today column, the exceptions with their reasons.
- `AGENTS.md`: how programs print now (point at `say!`), so new code uses it.
- `CONTEXT.md`: an entry with these rulings and the measurements.

- [ ] **Step 1: Migrate each crate,** running its host tests (`tryhttp` has them; the others are covered by the suite's sshd, httpd and svcd tests).
- [ ] **Step 2: Measure on matched builds:** `make benchmark`, the small programs' sizes, and httpd's and sshd's own tests.
- [ ] **Step 3: Run the gates.** Host tests in every crate (debug and release where CI runs both), the full suite, ruff check and format, and `uv run python tools/subset.py` exiting 0 with the libraries at zero apart from the recorded exceptions.
- [ ] **Step 4: Commit.** Then the final review and the PR flow. Suggested PR split, as #220 did:
  - PR 1: Tasks 1 and 2, the printing API and the constants. Programs can start using `say!` right away.
  - PR 2: Tasks 3 to 5.

As landed in 2c (2026-12-09), under (A), with the old forms and their bodies untouched:
- `trycrypto`: `hash_with` writes its rounds through `io::Line`, so no `fmt-macro` is left. passwd shrinks 2,675 trytes. `test_login` recomputes the hash passwd wrote on the host, and fails on a leading zero that login still reads back.
- `trysvc`: `GRACE_W`, a `DWord` like `sys::ticks_w`.
- `tryhttp`: `http_date_w`, `clf_date_w`, `parse_http_date_w` and `CLOCK_SET_W` in words; `ConfigError::write_message`; `Config::timeout_w`/`keepalive_w`, `Refusal::status_w`, `Request::content_length_w` (a `DWord`, which holds every `u64`). They write to an `FnMut(&[u8])`, not trystd's `Piece`: a crate that depends on trystd cannot run `cargo test` on the host (trystd's language items meet std's), and tryhttp's tests run there. `Refusal`'s unused `Display` became `Refusal::message`; `Debug` is test-only. Host tests hold each twin to its i64 form, each seen failing on a broken twin.
- `trystd`'s `build.rs` writes its cargo directives without `println!`.
- **`tryssh` is #223's (decided mid-flight, the owner, 2026-12-09).** All 42 `int-binary` are `u32` in the API ssh, sshd and ssh-keygen use, or in the bodies behind it. Twins under (A) would have moved no count, and `Link` and `disconnect` need a live connection, so their twins could not be tested before a caller existed. #223 changes tryssh's API to `B32` in place with its three callers. ssh has 224 trytes before its next page. The `Arc` exception (ruling 7) is recorded in `docs/rust-subset.md`.

## Owner's answers on the plan (2026-12-08)

- **Ruling 7, the `Arc` exception:** agreed.
- **Ruling 4:** the old `print!` family and `Write::write_fmt` stay until #223 has moved every caller. #223 carries a reminder to check and remove them.
- **`Hept`'s digit alphabet:** option A, balanced and trit-aligned, as ruling 2 gives it.
- **A raw octet is explicit:** `u8` is not a `Piece`. `trystd::io::form::Octet(u8)` writes one raw byte, so writing a byte instead of a number is always spelled out. A bare integer literal is a `usize` (the only integer piece) and writes in decimal.

## Owner's answers on PR 2 (2026-12-08)

Asked before Task 3's code, from the survey: trystd has 486 `int-binary`, and binary integers in 129 public function signatures and 32 public fields.

1. **The system-call edge: a real check.** `lib/rust-start.s`'s `sys` keeps taking and returning `i32`. `sys.rs` gets `Word` wrappers that every internal caller uses. A `Word` argument that does not fit an `i32` gives `E_INVAL` without making the call. The check lives once, in those wrappers, not at each call site, so each program carries one copy. A result widens with `Word::new`, which cannot fail for an `i32`. The few `i32` conversions at that edge stay in `sys.rs` as a recorded exception. A guest or host test shows an out-of-range argument gives `E_INVAL`.
2. **Twins are `_w`.** Where a public function has a binary integer in its signature, the `Word` form sits beside it as the same name plus `_w` (`process::id_w()`). #223 deletes the old form and renames each twin back, so std's names stay. A public field changes type in place only where nothing outside the libraries uses it. Otherwise the field stays, with a `_w` accessor beside it.
3. **`Duration` stays core's in this PR.** Internals stop naming `u64`/`u32` where they touch it. trystd's own `Duration`, with `Word` and `DWord` inside, comes in #223.
4. **Ticks and clock times are `DWord`,** as ruling 6 says. Their cost is measured.
5. **Three pull requests,** each from main after the previous one merges:
   - 2a: `sys`, `heap`, `random`, `time`, `os`, `env`, `users`.
   - 2b: `fs`, `net`, `process`, `signal`, `sync`, `thread`, `console`, and Task 4.
   - 2c: Task 5 and the docs.

Every PR measures `make benchmark` and the ten smallest programs' sizes against 6ee3c75. A program that crosses a page stops the work for the owner.
6. **Seeking to 2^31 is a fix (2026-12-08), and waits for whole-word system-call arguments (corrected 2026-12-09).** Today `File::seek` to position 2^31 (Start(2^31 - 1), then Current(1)) gives an unnamed error: fsd keeps the position, but its reply is cut to an `i32`, so a valid position becomes an error. The answer as first given assumed trystd made the cut. 2b found that fsd makes it first: its `sys::call` passes each argument to the `fs_sys` stub as an `i32` (`servers/fsd/src/sys.rs:51`), and its SYS_REPLY goes through it (`servers/fsd/src/lib.rs:318`); the kernel copies whole words. So the fix waits for whole-word system-call arguments, which neither trystd has (`call_w` still takes `i32` arguments: `sysw` narrows them) nor fsd and ipd. That is its own issue, #241, across all three (a shared system-call layer). In 2b, `File::seek` moves onto `call_w` and reads the reply whole, and the pin stays at "system error", its docstring naming fsd's cut. When that issue lands, the pin changes to 2147483648 in the same commit, and that commit's body and its pull request name it as an intended change in behaviour.
7. **The result comes back whole in a1 (2026-12-09).** `sysw` is a second label on `sys`'s entry, and its result is the i64 detrytus's ABI returns: the low 32 bits in a0, the rest as the high limb in a1 (abi.md 2.3), not through `sys_more`/rt$split. The old `call` reads a0 only, as before. Landed in 7c74b9e.
8. **2a is strictly additive: option (A) (2026-12-09).** Measured on sys: with the old forms delegating to the twins (B), six programs crossed a page (grep 9,862 trytes against its 9,841 line; passwd, su, ntpd, ssh-keygen, ssh). A word travels as two binary limbs, so every `to_i32`, comparison and `Word::new` costs instructions; one range test over all the arguments made `call_w` larger, not smaller (110 to 186 instructions). So in 2a every old public form keeps today's body, and each `_w` twin has its own: no program grows until #223. That holds for `time`, `os`, `env` and `users` too: "ticks and clock times are `DWord`" lands in the twins, and the internals flip in #223. Each module is measured; another ratchet rise is a decision for the owner.
9. **Temporary ratchet exception: sys.rs int-binary 77 to 82 (2026-12-09).** The five are start-code edge signatures (`from_i32`, `join`, `wide`) that (A) cannot offset while the old bodies stay. #223 removes the exception when it deletes them.
