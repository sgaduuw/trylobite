# 2026-12-06 · The Rust subset, PR 1

PR 1 of #210 draws the line `docs/rust-subset.md` states and holds the
tree to it; no code moves yet. The design is
`docs/superpowers/specs/2026-12-06-rust-subset-design.md`; the rulings
made while building it:

- **One mechanism: a checker and a ratchet.** `tools/rust/subset` parses
  each `.rs` file in scope with `syn` and prints one line per violation;
  `tools/subset.py` compares the counts per file and rule with
  `tools/rust-subset-baseline.txt` (247 entries at the start), and
  `tests/test_rust_subset.py` runs it in the suite. A count over the
  baseline fails, and so does one under it, so the baseline always tells
  the truth; `--update` only lowers.
- **The rule names** are the contract the subset compiler's front end
  will take over: `dyn-trait`, `float`, `int-binary`, `fmt-macro`,
  `core-fmt`, `derive-debug`, `derive-nonstd`, `asm`, `const-generic`,
  `alloc-other`, `async`, `union`, `unsafe-no-safety`. The design's
  `ffi-int` and `repr-int` became positions where `int-binary` is not
  counted; its `int-usize` (`as usize` on a word) needs types, so it is
  left to review until `Word` exists.
- **`fmt-macro` counts `trystd`'s `print!` family** by name: those
  macros reach `format_args!` inside `trystd`'s `macro_rules!` bodies,
  which the checker never parses, so their calls went unseen at first.
  Counting them raised `fmt-macro` from 127 to 181 with no code changed.
- **`core-fmt` counts the paths after a `use`:** `fmt::Result` after
  `use core::fmt;` reaches the same machinery as the `use`. The checker
  collects the names a file's `use` items bind to `fmt` or its items;
  counting them raised `core-fmt` from 13 to 58 with no code changed.
- **Module files gated at their `mod` declaration.** The scope drops a
  module file declared under a test-only cfg (`tryfs`'s `power.rs`,
  under `all(test, feature = "std")`); `tryfs`'s host-only `mem.rs`,
  declared under `feature = "std"`, is exempt from `int-binary` through
  `EXEMPT`. The baseline fell to 241 entries.
- **A hand raise of a baseline count** is allowed only with the reason
  stated in the pull request, where review sees it; otherwise fix the
  code or add an exemption. A conflicted baseline is resolved by taking
  either side and running `--update`.
- **Known gaps, documented rather than checked:** the panic family's
  format strings, and binary integers in `extern "C" fn` signatures
  trylobite defines itself (26, listed in the document as review items
  for the kernel and `trystd` migration).
- **`lib/rust/trystd/build.rs` is exempt from `int-binary`,** as
  host-only code, through an `EXEMPT` entry rather than a second
  mechanism for one file.
- **Clippy deferred.** The pinned toolchain is `profile = "minimal"`,
  without Clippy; it would have to run per crate for the riscv target
  with `-Zbuild-std`, slow inside the suite; it cannot see the generated
  program projects without extra plumbing; and one mechanism is one
  source of truth. A later PR may add a `clippy.toml` for editors.
- **`impl Trait`** in argument and return position is allowed, as
  monomorphised sugar for a generic; no rule counts it.
- **`#[derive(Debug)]`** is counted under its own rule, `derive-debug`
  (57 today). No `Debug` impl survives pruning in any program, so it
  costs nothing at run time, but `unwrap`, `expect`, `{:?}` and
  `assert_eq!` bound it at compile time. Removing all of them and
  building every non-test target showed 56 of today's 57 serve only
  tests; `io::ErrorKind`'s is
  needed by `io::Error`'s hand-written `Debug`, which `.unwrap()` on an
  `io::Result` needs (`PoisonError`'s is the other hand-written one).
  The document proposes test-only (`#[cfg_attr(test, derive(Debug))]`),
  with those three kept until their callers stop unwrapping, awaiting
  the owner.
- **The cryptography boundary.** Three files that call crates.io
  cryptography crates are exempt from `int-binary`; `tryssh` and the
  other callers of `trycrypto` are not. The crates.io crates themselves
  are a known gap before milestone 4.
- **What `core` and `alloc` trylobite reaches** was measured once, from
  the pruned translations of all 64 programs, the kernel, fsd and ipd:
  179 items of `core` (411 instances) and 86 of `alloc` (219), a floor
  since inlined code is not counted. Formatting and floats are 62 of
  `core`'s items, all from `fmt-macro`, `core-fmt` and `float` uses
  (panics abort without formatting). Method and figures are in the
  document; no tool is kept.
