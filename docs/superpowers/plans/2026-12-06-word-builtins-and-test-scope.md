# Word builtins (detrytus) and the subset's test-program scope (trylobite)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Two things. First, detrytus's translator gets the arithmetic builtins the ternary types will use, and keeps a word in one register from one builtin to the next. Second, trylobite's subset checker covers the test programs that run inside trylobite, and the owner's `derive-debug` decision is written down.

**Architecture:** Two pull requests, one per repository.
- **detrytus.** New `detrytus.*` builtins in `rust/tc/src/ll/lower.rs` (`builtin`), each lowered to one native instruction on a joined word. A peephole lets `join_word` hand back the word `split_word` started from, so chained builtins skip the split and join between them. Documented in `docs/rust.md` ("Words and the machine").
- **trylobite.** `tools/subset.py` brings `tests/*.rs` (the guest test programs) into scope. The baseline grows by their counts, and `docs/rust-subset.md` records the owner's `derive-debug` rule.

**Tech Stack:** Rust (detrytus `rust/tc`, `cargo test`); Python 3 with pytest and ruff (trylobite).

**Spec:** `docs/superpowers/specs/2026-12-06-rust-subset-design.md` (trylobite), sections "The ternary types" (PR 2 of "Order of work") and "Calls made after the builder check" (the cost of the builtins).

**Owner decisions since the spec (2026-12-06):**
- **Where `derive(Debug)` may appear.** It is allowed only in test code that runs on the host under `cargo test`: `#[cfg(test)]` modules, `*_tests.rs` and `tests.rs`, written as `#[cfg_attr(test, derive(Debug))]`. It is forbidden in anything trylobite builds and runs, including its own tests.
- **Packaging.** The test-program scope change goes into this same work package.

## Global Constraints

- **Two branches, two PRs.**
  - detrytus `feat/word-builtins` off detrytus `origin/main` (e94591b).
  - trylobite `feat/210-test-scope` off trylobite `origin/main` (013ac95).
  - Neither PR depends on the other.
- **No trylobite pin bump in this package.** Adopting the builtins is PR 3 (the `trynum` crate).
- **Builtin signatures:** a word is an `i64` on the Rust side, as for `detrytus.lw`.
- **Builtin results wrap** into the word's range, as every integer result does on the ISA (isa.md 7.x, "All integer results pass through `wrap`"). Checked arithmetic is not the builtins' job: `trynum` checks on the host under `debug_assertions` (spec).
- **Division by zero.** The ISA's `div` gives 0 and `rem` gives the dividend (isa.md, about line 471). The builtins expose that as it is. Whether `Word`'s `/` checks first is `trynum`'s decision (PR 3), not this PR's.
- **Repository rules.** Both repositories: no em-dashes or double hyphens in prose; comments explain why. detrytus: `cargo test` in `rust/` passes and `cargo clippy` is clean, as its CI does (check `.github/workflows` for the exact gates). trylobite: the suite, ruff check and format, and `uv run python tools/subset.py` exit 0.
- **Commits** end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Never force-push.

## Rulings (plan-level)

1. **No builtins for `B32` and `B64`.** Their operations are LLVM's own `and`, `or`, `xor`, shifts and wrapping `add`/`mul` on `i32`/`i64`, which `detrytus ll` already lowers to the binary operations (isa.md 7.6). The spec listed them under PR 2 as a precaution; nothing needs adding. If wrong, `trynum` finds a slow path and a builtin is added then.
2. **No `DWord` builtins.** `DWord` is built in `trynum` from two `Word`s or an `i128` (spec: the builder measures). This PR gives it `add`, `mul`, `mulh` and `cmp` on words, which are its building blocks. If wrong, a later detrytus PR adds a wide builtin.
3. **detrytus #109 stays its own PR.** The native-`div` fast path for the `ll$*div64` helpers is a different code path (wide integers, not builtins). If wrong, one more small PR.
4. **Tryte and Trit get no builtins of their own.** `trynum` computes in words and wraps to the tryte's or trit's range. The peephole keeps that cheap. If wrong, PR 3 asks for them.

## Review Focus

1. **Values at the edges of a word.** `wadd(WORD_MAX, 1)` must wrap to `-WORD_MAX`, as the machine does, and must not leave a value outside the word that `split_word` then mangles. (Test in Task 1.)
2. **The peephole when the word changes in between.** If `split_word(w)`'s limbs are used, then `w`'s register is reused or redefined, then `join_word` is called on the old limbs, the peephole must not return a stale register. It applies only while the limbs are still the unmodified results of that split. (Test in Task 2.)
3. **Limbs computed by ordinary Rust arithmetic.** An `i64` built by plain `+` (two limbs with a carry) that reaches a builtin must still be joined correctly, not short-circuited. (Test in Task 2.)
4. **Guest test programs that also have a host build.** A `tests/*.rs` file that is not built for detrytus must not be pulled into scope. (Test in Task 3.)
5. **Baseline raises.** The new scope raises counts. The PR must show this as a scope change, with the per-rule totals added, and not as unexplained raises. (Task 3, commit message and PR text.)

---

### Task 1 (detrytus): the word builtins

**Files:**
- Modify: `rust/tc/src/ll/lower.rs` (`builtin`: new arms; reuse `word`, `split_word`, `builtin_const`)
- Create: `rust/tc/tests/ll/words.rs` and its generated `words.ll`, following how the other `tests/ll/*.rs` and `*.ll` pairs are made (find the script or command the repository uses, and say which in the report)
- Modify: `rust/tc/tests/ll.rs` (a test that runs `words`)
- Modify: `docs/rust.md` ("Words and the machine": the builtin table)

**Interfaces:**
- Produces, each as an `extern "C"` function Rust declares with `#[link_name]`, all names exact:

| Builtin | Signature | Lowers to |
|---|---|---|
| `detrytus.wadd` | `(i64, i64) -> i64` | `add` |
| `detrytus.wsub` | `(i64, i64) -> i64` | `sub` |
| `detrytus.wmul` | `(i64, i64) -> i64` | `mul` (low word) |
| `detrytus.wmulh` | `(i64, i64) -> i64` | `mulh` (high word of the 54-trit product) |
| `detrytus.wdiv` | `(i64, i64) -> i64` | `div` (truncates; ÷0 gives 0) |
| `detrytus.wrem` | `(i64, i64) -> i64` | `rem` (sign of the dividend) |
| `detrytus.wcmp` | `(i64, i64) -> i32` | `cmp` (−1, 0, +1, as one limb) |
| `detrytus.wmin` / `detrytus.wmax` | `(i64, i64) -> i64` | `min` / `max` |
| `detrytus.tmin` / `detrytus.tmax` | `(i64, i64) -> i64` | the `tmin` / `tmax` pseudos (trit-wise Kleene AND and OR) |
| `detrytus.wsh` | `(i64, i32) -> i64` | `sh` (left by n trits; negative n shifts right) |

Negation needs no builtin: `wsub(0, x)` is trit-wise negation in balanced ternary.

- [ ] **Step 1: Write the failing test program.** `tests/ll/words.rs` declares the builtins, computes each on chosen values, and prints or exits with the results. Its expected output, asserted in `tests/ll.rs`, must include:
  - `wadd(WORD_MAX, 1) == -WORD_MAX` and `wsub(-WORD_MAX, 1) == WORD_MAX`, where `WORD_MAX = (3^27 - 1) / 2 = 3_812_798_742_493`;
  - `wmul(2_000_000, 3_000_000)` and `wmulh` of the same pair, reconstructing the exact product `6 × 10^12` as `hi × 3^27 + lo`;
  - `wdiv(-7, 2) == -3`, `wrem(-7, 2) == -1`, `wdiv(5, 0) == 0`;
  - `wcmp(-1, 1) == -1`, `wcmp(4, 4) == 0`, `wcmp(WORD_MAX, -WORD_MAX) == 1`;
  - `wmin` and `wmax` on a mixed-sign pair;
  - `tmin(13, -13) == -13` and `tmax(13, -13) == 13`, where 13 is `+++` in balanced ternary and −13 is `---`, so the trit-wise result is visible;
  - `wsh(1, 3) == 27`, `wsh(27, -3) == 1`, `wsh(WORD_MAX, 1)` wrapped.
- [ ] **Step 2: Run it to verify it fails.** Run `cargo test -p detrytus-tc --test ll words` (adjust to the crate's real package name). Expected: FAIL, "detrytus.wadd is not a detrytus builtin".
- [ ] **Step 3: Implement the arms in `builtin`.** Each joins its word arguments with `word`, emits one instruction into a fresh vreg, and returns `split_word` of it. `wcmp` returns a single limb, like `lw32`. `wsh`'s count is a plain `i32` scalar, not a word. `tmin`/`tmax` emit the pseudo the assembler names.
- [ ] **Step 4: Run it to verify it passes,** together with the whole `rust/tc` test suite. Expected: all pass.
- [ ] **Step 5: Document.** Add the rows to `docs/rust.md`'s builtin table, with one sentence saying the results wrap as the ISA does and that division by zero gives 0.
- [ ] **Step 6: Commit** with the message `tc: word builtins: wadd, wsub, wmul, wmulh, wdiv, wrem, wcmp, wmin, wmax, tmin, tmax, wsh`.

### Task 2 (detrytus): keep a word in one register between builtins

**Files:**
- Modify: `rust/tc/src/ll/lower.rs` (`split_word`, `join_word`, plus the state they share on the lowering struct)
- Modify: `rust/tc/tests/ll.rs` and the `words` program, or a new small IR text test through `run_text`
- Modify: `docs/rust.md` (one sentence: a builtin's result passed straight to another builtin stays one word)
- Modify: `CONTEXT.md` (a 2026-12-06 entry covering both tasks, with the reasons for rulings 1, 2 and 4)

**Interfaces:**
- Consumes: Task 1's builtins.
- Produces: `join_word(lo, hi)` returns the original word register `w` when `(lo, hi)` are exactly the limb registers `split_word(w)` returned, and both are still unmodified. Otherwise it joins as it does today.

- [ ] **Step 1: Write the failing tests:**
  - **Chained builtins.** Translate `wadd(wadd(a, b), c)` (IR text through `translate_text`, or the `words` program). Assert that the emitted assembly for that function has no `band` or `bsh` between the two `add`s. Count the instructions between them, or check that the second `add` reads the first's register.
  - **Correctness unchanged.** The value of the chained expression at the word's edges: `wadd(wadd(WORD_MAX, 1), -1) == WORD_MAX - 1`. Work it out under wrapping and write the exact constant in the test.
  - **Review Focus 2.** A case where the split's limbs feed a join only after the word's register could have been redefined, for example the result of a split passed through a phi or a loop. The result must be right. If the implementation cannot tell, it must fall back to joining.
  - **Review Focus 3.** An `i64` computed with plain IR `add` on limbs, then passed to `wadd`, gives the right value.
- [ ] **Step 2: Run them to verify they fail.** The chained test should fail; the correctness tests may already pass, and that's fine; note it.
- [ ] **Step 3: Implement the peephole.** Record, for each word register `split_word` splits, its limb pair. In `join_word`, return the word when the pair matches and no instruction has written either limb since. The simplest sound rule: the mapping lives only within one basic block and is cleared at every label and branch. Vregs are written once, so a limb register can't change inside a block; check that this holds in `lower.rs` and say so in a comment.
- [ ] **Step 4: Run all `rust/tc` tests, then the repository's whole test suite and clippy.** Expected: everything passes, clippy is clean.
- [ ] **Step 5: Measure.** Run a small benchmark of 1,000 chained `wadd`s through a loop, steps before and after the peephole (`detrytus run` reports steps). Put the figure in CONTEXT.md and the PR.
- [ ] **Step 6: Commit** with the message `tc: a word passed from one builtin to the next stays one word`.

### Task 3 (trylobite): the guest test programs join the subset's scope

**Files:**
- Modify: `tools/subset.py` (`scope_files`)
- Modify: `tools/rust-subset-baseline.txt` (regenerated)
- Modify: `tests/test_rust_subset.py`
- Modify: `docs/rust-subset.md`: the scope text; the `derive-debug` section, changed from "awaiting the owner" to the owner's rule; the Today column
- Modify: `CONTEXT.md` (a 2026-12-06 entry: the owner's rule and the scope change)

**Interfaces:**
- Consumes: `scope_files`, `violations`, `EXEMPT` and the baseline format, as they are on trylobite main.
- Produces: `scope_files()` also returns the `tests/*.rs` files that trylobite builds for detrytus and runs inside the system. Files under `tests/` that are not guest programs stay out.

- [ ] **Step 1: Find which `tests/*.rs` files are guest programs.** Look at how the suite builds them (`tools/fs.py`, `tests/conftest.py`, and the tests that use them). If every `tests/*.rs` file is a guest program, the rule is simply "top-level `tests/*.rs`". If not, the rule must tell them apart; name the mechanism.
- [ ] **Step 2: Write the failing tests:**
  - `test_guest_test_programs_are_in_scope`: `scope_files()` contains `tests/asuser.rs` and `tests/rpipe.rs` (or two real guest programs Step 1 found), and still contains no `*_tests.rs`, no `tests.rs` and nothing under `tools/`.
  - `test_host_only_test_files_stay_out`, for Review Focus 4: whatever Step 1 found that is not a guest program stays out. If there is none, assert the rule on a synthetic git tree the way the existing scope tests do.
- [ ] **Step 3: Run them to verify they fail.** Expected: the first fails, since `tests/` is excluded today.
- [ ] **Step 4: Change `scope_files`,** with a comment citing the owner's rule ("in-system tests follow the subset").
- [ ] **Step 5: Regenerate the baseline.** The counts rise, so `--update` refuses. Delete it and run `--init`, or edit it by hand. The commit message lists the per-rule totals added and says the rise is the new scope, not new code. Check that the only new entries are `tests/*.rs` paths, and say so in the report.
- [ ] **Step 6: Update the document and CONTEXT.**
  - The `derive-debug` section becomes the rule as decided: allowed only as `#[cfg_attr(test, derive(Debug))]` in host-run test code, forbidden in everything trylobite builds and runs, its own test programs included. The 56 test-only derives move to `cfg_attr` in each crate's migration PR. The three in normal code (`io::ErrorKind`, plus the hand-written `io::Error` and `PoisonError` impls) go when the `unwrap()` calls that need them are replaced, which `core-fmt` reaching zero requires anyway.
  - The scope text says guest test programs are in.
  - Recount the Today column from the new baseline.
- [ ] **Step 7: Run the gates.** Run `uv run pytest tests/test_rust_subset.py`, ruff check and format, `uv run python tools/subset.py` (exit 0), and the full suite. Expected: all pass.
- [ ] **Step 8: Commit** with the messages `tools: subset, trylobite's guest test programs are in scope (#210)` and `docs: rust-subset, the owner's derive-debug rule (#210)`.
