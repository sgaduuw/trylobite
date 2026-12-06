# Rust subset, PR 1: the document, the checker and the ratchet

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** trylobite's test suite enforces the Rust subset of #210. A host-side checker counts every feature outside the subset, and a checked-in baseline of today's counts may only shrink. No trylobite code changes.

**Architecture:**
- **Checker:** a host Rust tool, `tools/rust/subset`, parses each file with `syn` and prints one line per violation, naming the rule.
- **Driver:** a Python module, `tools/subset.py`, picks the files in scope, runs the checker, applies the per-file exemptions, and compares the counts with `tools/rust-subset-baseline.txt`.
- **Enforcement:** a pytest test runs the driver, so CI and the local suite enforce it.
- **The subset itself:** `docs/rust-subset.md` states it, rule by rule, under the same rule names.

**Tech Stack:** Rust 2024 edition; `syn` 2 (features `full`, `visit`, `parsing`) and `proc-macro2` 1 (feature `span-locations`). Python 3 with pytest and ruff, following the repository's existing tests.

**Spec:** `docs/superpowers/specs/2026-12-06-rust-subset-design.md` (approved 2026-12-06). Read its "Decisions", "The subset", "Enforcement" and "Calls made after the builder check" sections before starting.

## Global Constraints

- PR 1 moves no code. Only new files, the CI workflow, and docs change.
- Rule names are stable, lower-case and hyphenated. The same names appear in the checker, the baseline, the exemption table and `docs/rust-subset.md`.
- **In scope:** git-tracked `*.rs` files under `kernel/rust`, `lib/rust`, `user/rust`, `bin`, `sbin`.
- **Out of scope:**
  - files named `*_tests.rs` or `tests.rs`;
  - any path with a `tests/` component;
  - items under `#[cfg(test)]`, and `#[test]` functions;
  - everything under `tools/`.
- **Host-only code:** items under `#[cfg(feature = "std")]` are exempt from `int-binary` only.
- **Allowed integers:** `u8` (octets) and `usize` (indexing) are allowed everywhere.
- **ABI-forced types:** binary integer types are allowed, and not counted:
  - in foreign items (`extern "C" { ... }` blocks);
  - in the signature of an `extern "C" fn`;
  - inside `#[repr(...)]` attributes.
- **The baseline only shrinks.** `--update` may lower counts and remove entries, never raise or add. A raise is a hand edit, visible in review.
- **Repository rules:** no em-dashes or double hyphens in prose (AGENTS.md); comments explain why; `uv run ruff check tests tools` and `uv run ruff format --check tests tools` pass.
- **Commits** end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Never force-push; merge main into the branch instead.

## Rulings (plan-level, recorded for review)

1. **No Clippy in PR 1.** The spec says to use Clippy's `disallowed-*` lints where they reach, and the checker for the rest. This plan puts every rule in the checker:
   - the pinned toolchain is `profile = "minimal"` without clippy;
   - Clippy would have to run per crate for the riscv target with `-Zbuild-std`, which is slow inside the suite;
   - Clippy can't see the generated program projects without extra plumbing.

   One mechanism also has one source of truth. If wrong, a later PR adds a `clippy.toml` for editors; nothing here blocks it. The document says so.
2. **`impl Trait` is allowed** in both argument and return position, as monomorphised sugar. No rule counts it.
3. **`#[derive(Debug)]` is counted under its own rule, `derive-debug`,** so the baseline measures its use. The keep-test-only-or-forbid decision is made in the document from that count.
4. **The `core`/`alloc` measurement is a one-off.** Its method (commands) and results go in `docs/rust-subset.md`, and no tool is committed for it.

## Review Focus

1. **Tokens inside macros.** `syn` doesn't parse macro bodies, so `vec![0u32; 4]`, `matches!(x, 1.0)` and `macro_rules!` bodies hide types. The checker must scan macro token streams for the forbidden type identifiers and literal suffixes, or the baseline undercounts and later code slips through. (Test in Task 1.)
2. **Identifiers that only look like types.** A variable `u32_count`, a string `"u64"`, or a field `f64s` must not count. Only an identifier exactly equal to a type name, or a literal suffix, counts. (Test in Task 1.)
3. **Test code inside normal files.** A `#[cfg(test)] mod tests` or a `#[test] fn` in an in-scope file must be skipped entirely, or migration PRs fight test code. (Test in Task 1.)
4. **Files the checker can't parse.** They must fail the suite loudly with the file named. Skipping them silently would let anything in. (Test in Task 2.)
5. **Paths in the baseline that no longer exist,** such as a deleted or renamed file. These must show as "under" and be removed by `--update`, not linger. (Test in Task 2.)

---

### Task 1: The checker, `tools/rust/subset`

**Files:**
- Create: `tools/rust/subset/Cargo.toml` (package `rust-subset`, bin `rust-subset`, edition 2024, `publish = false`)
- Create: `tools/rust/subset/src/main.rs` (command line and output)
- Create: `tools/rust/subset/src/rules.rs` (the visitor: `pub fn check(source: &str) -> Result<Vec<Violation>, String>`)
- Modify: `.github/workflows/*.yml`: add a step "rust-subset's tests" running `cargo test` in `tools/rust/subset`, next to the existing trystd/tryhttp host test steps
- Modify: `.gitignore` if `tools/rust/subset/target` is not already covered

**Interfaces:**
- Produces:
  - **Command line:** `rust-subset FILE...`.
  - **Output:** for each violation, one line on stdout: `FILE\tLINE\tRULE`. `FILE` is printed exactly as given, `LINE` is 1-based, and the lines are sorted by file, then line, then rule.
  - **Exit status:** 0 when every file parsed, whether or not there were violations. 2 on a file that can't be read or parsed, with `rust-subset: FILE: WHY` on stderr. Checking stops at the first bad file.
  - **Library:** `pub struct Violation { pub line: usize, pub rule: &'static str }` and `pub fn check(source: &str) -> Result<Vec<Violation>, String>`.

**Rules** (exact names; one violation per occurrence):

| Rule | Counts |
|---|---|
| `dyn-trait` | each `dyn Trait` type (`TypeTraitObject`, including inside `Box<…>` and `&…`) |
| `float` | each `f32`/`f64` type, and each float literal (`1.0`, `2e3`, a `_f64` suffix) |
| `int-binary` | each `i8 i16 i32 i64 i128 isize u16 u32 u64 u128`: as a type (including `as` casts), as a path's first segment (`i64::MAX`), or as a literal suffix (`5u32`) |
| `fmt-macro` | each invocation of `format!`, `format_args!`, `write!`, `writeln!` |
| `core-fmt` | each path through `core::fmt`, `alloc::fmt` or `std::fmt`, including `use` items |
| `derive-debug` | each `Debug` in a `#[derive(...)]` |
| `derive-nonstd` | each derive other than `Clone Copy PartialEq Eq PartialOrd Ord Debug Default Hash` |
| `asm` | each `asm!`, `global_asm!`, `naked_asm!` |
| `const-generic` | each const generic parameter whose type is not `usize` |
| `alloc-other` | each use of `BTreeMap BTreeSet VecDeque BinaryHeap LinkedList Rc Arc Cow HashMap HashSet` as a type or path segment |
| `async` | each `async` fn or block, and each `.await` |
| `union` | each `union` item |
| `unsafe-no-safety` | each `unsafe` block, fn or impl without a line containing `SAFETY` in the 3 source lines above it or on its own line |

- **Skipped:** items and blocks with `#[cfg(test)]` or `#[test]`.
- **ABI-forced positions:** `int-binary` is not counted there (Global Constraints).
- **`cfg(feature = "std")` items:** not counted for `int-binary`.
- **Macro invocations and `macro_rules!` bodies:** scan the token stream. Identifiers exactly equal to an `int-binary` or `float` type name count under that rule, and so do literals with those suffixes or float literals.

- [ ] **Step 1: Write the failing tests** in `tools/rust/subset/src/rules.rs` (`#[cfg(test)] mod tests`). Use a helper `fn rules(src: &str) -> Vec<&'static str>`, which returns the rule names from `check` in order.

```rust
#[test] fn dyn_in_box_and_ref() { assert_eq!(rules("fn f(a: &dyn T, b: Box<dyn T>) {}"), ["dyn-trait", "dyn-trait"]); }
#[test] fn binary_ints_as_type_cast_path_and_suffix() {
    assert_eq!(rules("fn f(x: u32) -> i64 { let y = x as u64; i64::MAX + 5u16 as i64 }"),
               ["int-binary"; 6]);
}
#[test] fn u8_and_usize_are_fine() { assert!(rules("fn f(b: u8, i: usize) -> usize { i + b as usize }").is_empty()); }
#[test] fn lookalike_identifiers_do_not_count() {
    assert!(rules(r#"fn f(u32_count: u8) { let f64s = "u64"; let _ = (u32_count, f64s); }"#).is_empty());
}
#[test] fn floats() { assert_eq!(rules("fn f() -> f64 { 1.5 }"), ["float", "float"]); }
#[test] fn tokens_inside_macros() {
    assert_eq!(rules("fn f() { let v = vec![0u32; 4]; }"), ["int-binary"]);
    assert_eq!(rules("macro_rules! m { () => { 0i64 } }"), ["int-binary"]);
}
#[test] fn fmt() {
    assert_eq!(rules("use core::fmt::Write; fn f(s: &mut S) { let _ = write!(s, \"x\"); let _ = format!(\"y\"); }"),
               ["core-fmt", "fmt-macro", "fmt-macro"]);
}
#[test] fn derives() {
    assert_eq!(rules("#[derive(Clone, Debug, Serialize)] struct S;"), ["derive-debug", "derive-nonstd"]);
}
#[test] fn test_code_is_skipped() {
    assert!(rules("#[cfg(test)] mod tests { fn f(x: u32) {} } #[test] fn t() { let _: f64 = 1.0; }").is_empty());
}
#[test] fn abi_forced_ints_are_allowed() {
    assert!(rules("unsafe extern \"C\" { fn lw32(p: *const u8) -> i32; } #[repr(u32)] enum E { A } \
                   #[unsafe(no_mangle)] pub extern \"C\" fn main(argc: i32) -> i32 { 0 }").is_empty());
}
#[test] fn std_feature_items_skip_int_rule_only() {
    assert_eq!(rules("#[cfg(feature = \"std\")] fn f(x: u64) -> f64 { 0.0 }"), ["float", "float"]);
}
#[test] fn unsafe_needs_safety_comment() {
    assert_eq!(rules("fn f() { unsafe { g() } }"), ["unsafe-no-safety"]);
    assert!(rules("fn f() {\n    // SAFETY: g has no preconditions.\n    unsafe { g() }\n}").is_empty());
}
#[test] fn the_rest() {
    assert_eq!(rules("fn f<const N: u8>() {} async fn g() { h().await } union U { a: u8 } \
                      fn k(m: BTreeMap<u8, u8>) {} fn a() { core::arch::asm!(\"nop\") }"),
               ["alloc-other", "asm", "async", "async", "const-generic", "union"]); // one line: sorted by rule
}
#[test] fn parse_error_is_an_error() { assert!(check("fn (").is_err()); }
```

The first assertion of `abi_forced_ints_are_allowed` contains an `unsafe extern` block. Give that block a `// SAFETY` comment in the test source, so `unsafe-no-safety` doesn't fire. Alternatively, decide that an `unsafe extern` block counts as a declaration rather than an unsafe operation, and say so in the module comment. Pick one and keep the test consistent with it.

- [ ] **Step 2: Run the tests to verify they fail.** Run `cargo test` in `tools/rust/subset`. Expected: they fail to compile, or every test fails, because `check` doesn't exist yet.

- [ ] **Step 3: Implement `check`** as a `syn::visit::Visit` over `syn::parse_file`. Line numbers come from `proc_macro2` span locations. `unsafe-no-safety` reads the raw source lines. Macro token scanning walks `proc_macro2::TokenStream` recursively. Sort the result by line, then rule, before returning.

- [ ] **Step 4: Implement `main`** with the interface above: read each file, call `check`, print, and exit 0 or 2.

- [ ] **Step 5: Run the tests to verify they pass.** Run `cargo test` in `tools/rust/subset`. Expected: all tests pass, and `cargo build --release` is clean with no warnings.

- [ ] **Step 6: Commit**

```bash
git add tools/rust/subset .github/workflows .gitignore
git commit -m "tools: rust-subset, a checker for the Rust subset's rules (#210)"
```

### Task 2: The driver, the baseline and the suite test

**Files:**
- Create: `tools/subset.py`
- Create: `tools/rust-subset-baseline.txt` (generated)
- Create: `tests/test_rust_subset.py`

**Interfaces:**
- Consumes: Task 1's `rust-subset FILE...` and its output format.
- Produces (in `tools/subset.py`):
  - `ROOT: Path` is the repository root.
  - `BASELINE: Path` is `ROOT / "tools" / "rust-subset-baseline.txt"`.
  - `SCOPE_DIRS = ("kernel/rust", "lib/rust", "user/rust", "bin", "sbin")`.
  - `EXEMPT: dict[str, tuple[frozenset[str], str]]` maps a repository-relative path to (the rules exempted, the reason).
  - `class SubsetError(Exception)`.
  - `def scope_files(root: Path = ROOT) -> list[str]` returns sorted repository-relative paths, from `git ls-files`, with the scope rules of the Global Constraints applied.
  - `def checker_binary() -> str` returns `$RUST_SUBSET`, or else builds `tools/rust/subset` with `cargo build --release --quiet` once per run, following `tools/fs.py`'s `tryfs_binary`. It raises `SubsetError` on a build failure.
  - `def violations(files: list[str], root: Path = ROOT) -> dict[tuple[str, str], int]` maps (path, rule) to a count, after `EXEMPT`. It raises `SubsetError(stderr)` when the checker exits non-zero.
  - `def read_baseline(path: Path = BASELINE) -> dict[tuple[str, str], int]`.
  - `def write_baseline(counts: dict[tuple[str, str], int], path: Path = BASELINE) -> None`. The format is a comment header of lines starting with `#` that say what the file is and how to lower it, then `PATH\tRULE\tCOUNT` lines sorted by path and then rule.
  - `def compare(found: dict, baseline: dict) -> list[str]` returns one message per (path, rule) that differs, sorted:
    - over: `PATH: RULE: N, baseline M: outside the Rust subset (docs/rust-subset.md)`. A key missing from the baseline counts as M = 0.
    - under: `PATH: RULE: N, baseline M: lower the baseline (uv run python tools/subset.py --update)`. A key missing from found counts as N = 0.
  - `def update(found: dict, baseline: dict) -> dict` returns the new baseline: each key's count from found, with keys whose count fell to 0 removed. It raises `SubsetError` naming every key whose count would rise or that is new.
  - `main()`: `python tools/subset.py` prints `compare`'s messages and exits 1 if there are any. `--update` writes `update(...)` and prints what changed.

**`EXEMPT`'s first entries:** each in-scope file that imports or calls a crates.io cryptography crate (`sha2`, `chacha20`, `poly1305`, `curve25519_dalek`, `ed25519_dalek`, `x25519_dalek`, `subtle`, `base64ct`, `hmac`, `pbkdf2`) is exempt from `int-binary`, with the reason "converts at a crates.io cryptography crate's interface (spec: The cryptography boundary)". A file that only names an algorithm in a string or comment is not exempt. Expected:
- `kernel/rust/trykern/src/random.rs`
- `lib/rust/trycrypto/src/lib.rs`
- `lib/rust/trycrypto/src/password.rs`

Check each candidate that `git grep` finds, and add only files with a real `use` or path call.

- [ ] **Step 1: Write the failing tests** in `tests/test_rust_subset.py`:

```python
from tools import subset

def test_the_tree_is_within_its_baseline():
    found = subset.violations(subset.scope_files())
    assert subset.compare(found, subset.read_baseline()) == []

def test_compare_reports_over_new_and_under():
    base = {("a.rs", "float"): 2, ("b.rs", "dyn-trait"): 1}
    found = {("a.rs", "float"): 3, ("c.rs", "async"): 1}
    msgs = subset.compare(found, base)
    assert msgs == [
        "a.rs: float: 3, baseline 2: outside the Rust subset (docs/rust-subset.md)",
        "b.rs: dyn-trait: 0, baseline 1: lower the baseline (uv run python tools/subset.py --update)",
        "c.rs: async: 1, baseline 0: outside the Rust subset (docs/rust-subset.md)",
    ]

def test_update_lowers_and_drops_but_never_raises():
    base = {("a.rs", "float"): 2, ("gone.rs", "dyn-trait"): 1}
    assert subset.update({("a.rs", "float"): 1}, base) == {("a.rs", "float"): 1}
    with pytest.raises(subset.SubsetError, match="a.rs: float"):
        subset.update({("a.rs", "float"): 3}, base)
    with pytest.raises(subset.SubsetError, match="new.rs: union"):
        subset.update({("new.rs", "union"): 1}, base)

def test_baseline_round_trips(tmp_path):
    counts = {("x.rs", "float"): 4, ("a/b.rs", "int-binary"): 12}
    subset.write_baseline(counts, tmp_path / "b.txt")
    assert subset.read_baseline(tmp_path / "b.txt") == counts

def test_scope():
    files = subset.scope_files()
    assert "kernel/rust/trykern/src/word.rs" in files and "bin/sh/glob.rs" in files
    assert not [f for f in files if f.startswith("tools/") or f.endswith("_tests.rs")
                or f.endswith("/tests.rs") or "/tests/" in f]

def test_every_exemption_names_a_file_in_scope_and_a_reason():
    files = set(subset.scope_files())
    for path, (rules, reason) in subset.EXEMPT.items():
        assert path in files and rules and reason

def test_an_unparsable_file_fails_loudly(tmp_path):
    bad = tmp_path / "bad.rs"
    bad.write_text("fn (")
    with pytest.raises(subset.SubsetError, match="bad.rs"):
        subset.violations([str(bad)], root=tmp_path)

def test_end_to_end_counts(tmp_path):
    f = tmp_path / "x.rs"
    f.write_text("fn f(a: &dyn T, b: u32) {}\n")
    assert subset.violations(["x.rs"], root=tmp_path) == {("x.rs", "dyn-trait"): 1, ("x.rs", "int-binary"): 1}
```

`violations` runs the checker with `cwd=root` and file paths relative to it, so `test_end_to_end_counts` can use a relative path.

- [ ] **Step 2: Run the tests to verify they fail.** Run `uv run pytest tests/test_rust_subset.py -v`. Expected: an ImportError or AttributeError on `tools.subset`.

- [ ] **Step 3: Implement `tools/subset.py`** to the interface above.

- [ ] **Step 4: Generate the baseline.** Write it with `write_baseline(violations(scope_files()))`. This is the one time it is written from scratch: add an `--init` flag that is only allowed when no baseline file exists, or do it from a Python one-liner. Read through it and check that the counts look plausible against the spec's survey: `int-binary` should be large, `dyn-trait` small, `fmt-macro` in about 15 files.

- [ ] **Step 5: Run the tests to verify they pass.** Run `uv run pytest tests/test_rust_subset.py -v`. Expected: all pass. Then run `uv run ruff check tests tools` and `uv run ruff format --check tests tools`. Expected: both clean.

- [ ] **Step 6: Prove the ratchet bites.** Temporarily add `fn _x(_: u32) {}` to `bin/hello.rs` and run `uv run python tools/subset.py`. Expected: exit 1 and `bin/hello.rs: int-binary: N+1, baseline N: outside the Rust subset`. Revert the change.

- [ ] **Step 7: Commit**

```bash
git add tools/subset.py tools/rust-subset-baseline.txt tests/test_rust_subset.py
git commit -m "tools: the Rust subset's ratchet: a baseline the suite holds the tree to (#210)"
```

### Task 3: `docs/rust-subset.md`, the `core` measurement, and the links

**Files:**
- Create: `docs/rust-subset.md`
- Modify: `docs/roadmap.md` (link it under "Rust stays, for its safety")
- Modify: `AGENTS.md` (one paragraph next to the roadmap pointer: new code stays within `docs/rust-subset.md`, and the suite's ratchet enforces it)
- Modify: `CONTEXT.md` (a 2026-12-06 entry for this PR: the rulings above, Clippy deferred and why, the rule names)

**Interfaces:**
- Consumes: the rule names (Task 1), the baseline (Task 2), and the spec's "The subset" and "The ternary types".

- [ ] **Step 1: Measure what `core` and `alloc` reach.** Build the programs and the kernel with the pinned toolchain (`make` and `make kernel`). Take the translated program and kernel modules, prune each to what it reaches (`detrytus ll --prune`, detrytus `docs/rust.md`), and count the distinct functions from `core` and from `alloc`, using the mangled crate names. Report:
  - the count per program, and the union across all programs and the kernel;
  - the top modules by function count (for example `fmt`, `iter`, `slice`, `str`, `num`);
  - how many of the `fmt` functions exist only because of `fmt-macro`, `core-fmt` and `derive-debug` uses.

  Keep the exact commands; they go in the document.

- [ ] **Step 2: Write `docs/rust-subset.md`**, in this order:
  1. **Purpose:** what the subset is for and what enforces it, citing the roadmap.
  2. **The integer rule,** as the spec states it: `Trit`, `Tryte`, `Word` and `DWord` for ordinary values, `u8` for octets, `B32`/`B64` for binary algorithms, `usize` only for indexing. Say that the types arrive in a later PR, and that until then `int-binary` is held at its baseline.
  3. **A table of every rule from Task 1:** rule name, allowed / limited / forbidden, reason, replacement.
  4. **Allowed without a rule:** the spec's "Allowed" list, plus `impl Trait` (ruling 2).
  5. **`derive-debug`:** the count from the baseline and Step 1's `fmt` figure, and a proposal (test-only, or forbidden) marked as awaiting the owner's decision.
  6. **Exemptions:** test code, host-only code, the ABI-forced positions, the cryptography files, and the crates.io crates as a known gap before milestone 4.
  7. **The ratchet:** how to read a failure, and how to lower the baseline.
  8. **The `core`/`alloc` measurement:** commands and results from Step 1, and what they mean for a small core of trylobite's own.
  9. **Clippy:** deferred, with the reasons from ruling 1.
  10. **Towards the compiler's front end:** the rule names are the contract the subset compiler will take over (spec decision 4).

  Follow the repository's prose rules: no em-dashes and no double hyphens.

- [ ] **Step 3: Update the links and CONTEXT** as listed under Files.

- [ ] **Step 4: Run the gates.** Run the full suite (`uv run pytest -n auto --dist worksteal`), `cargo test` in `tools/rust/subset`, `uv run ruff check tests tools` and `uv run ruff format --check tests tools`. Expected: everything passes, and the suite count is the previous count plus Task 2's tests.

- [ ] **Step 5: Commit**

```bash
git add docs/rust-subset.md docs/roadmap.md AGENTS.md CONTEXT.md
git commit -m "docs: the Rust subset trylobite may use, and what core it reaches (#210)"
```
