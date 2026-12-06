# The Rust subset and ternary integer types (#210)

Status: design, for approval. Builder check done; its questions are
settled below. Issue #210; tracker #211; roadmap
`docs/roadmap.md` milestone 1. Folds in #208.

## Intent

trylobite will build itself with its own compiler (roadmap milestone 4):
a compiler for a subset of Rust, written in that subset, emitting
detrytus code directly. That compiler can only be built if trylobite's
Rust stays inside a subset small enough for a home-grown compiler, and
the sooner the line is drawn, the less code has to move.

At the same time the owner wants the 32/64/128-bit integers gone from
trylobite's code. They come from compiling for a 32-bit binary target:
words get truncated to 32 bits by accident (three bugs in #204), and
64-bit arithmetic runs as two 32-bit halves (#207, detrytus #109). The
subset replaces them with ternary types.

Host rustc stays the safety checker throughout: everything in the subset
must also be valid Rust that rustc accepts.

## Goals

- A written subset, `docs/rust-subset.md`, of the Rust trylobite code may
  use, with a reason for each line drawn.
- Ternary integer types for ordinary values, binary-width types only
  where a binary definition makes them unavoidable.
- Enforcement in the test suite from the first PR, so nothing new falls
  outside the subset.
- Today's code moved into the subset over a series of PRs, without the
  suite ever going red.

## Non-goals

- The subset compiler itself (milestone 4).
- Changing the build: trylobite keeps compiling with rustc and
  `detrytus ll` until the subset compiler exists.
- Wall-clock or step speed as a goal. The ternary types do make
  arithmetic cheaper on today's path; that is a side effect, measured but
  not required.

## Anti-goals

- **Losing safety.** The subset narrows what the compiler must support;
  it never removes a check. No rule may push code towards more `unsafe`.
- **Silent behaviour changes.** Moving code to ternary types must not
  change what a program does on any input the old code handled
  correctly. Where an `i64` or `u32` computation relied on 2^32 or 2^64
  wrapping, that is a binary algorithm and keeps a binary type.
- **A rule nobody can follow.** Every forbidden feature must have a
  stated replacement.

## Decisions (the owner's)

1. **Subset size: the middle option.** Static generics, simple traits,
   closures and basic `alloc` stay. `dyn`, `u128`, floats and `format!`
   go, replaced by simple formatting of trylobite's own. Rejected:
   allowing everything today's code uses (the compiler would have to
   handle all of `core`'s machinery); a minimal C-like Rust with no
   closures or generics (small compiler, but it gives up what makes Rust
   pleasant and safe to write).
2. **Ternary types, unless truly impossible.** `Trit`, `Tryte` and `Word`
   for ordinary values, `DWord` (two words) for values that run past a
   word. `u8` only for octets (file contents, network
   data, devices). Binary algorithms (SHA-256, the curve arithmetic,
   IP checksums, binary protocol fields) get library types `B32` and
   `B64`. No `u16`, `u32`, `u64`, `u128`, `i16`, `i32`, `i64`, `i128`,
   `isize` in trylobite code outside those types' own implementation.
   `usize` stays only as Rust's index type, reached from a `Word` by a
   checked conversion.
3. **Overflow: wrap in release, checked in tests.** `Word` arithmetic
   wraps into the word's range as the ISA's `wrap` does in release
   builds, and fails loudly in test builds, as Rust's own debug and
   release builds do.
4. **Enforcement: lints plus a ratchet now, the subset compiler's front
   end later.** Clippy's `disallowed-*` lints and `#![forbid]` where they
   reach, a small host-side checker for the rest, and a baseline of
   today's violations that may only shrink. Later, the subset compiler's
   front end takes over as the checker: whatever it accepts is in the
   subset (roadmap milestone 4).

## Approaches considered

| | Enforcement | Trade-off |
|---|---|---|
| **1. Lints plus a ratchet (chosen)** | Clippy where it reaches, a `syn`-based checker for the rest, a shrinking baseline | Works from day one; two mechanisms to keep in step |
| 2. One custom checker | Everything in one `syn`-based tool | One source of truth, but repeats Clippy, and `syn` is not in the subset, so nothing carries into the compiler |
| 3. The subset compiler's front end | The compiler accepts or rejects | Strongest, but pulls milestone 4 forward; the migration would wait months. Chosen as the end state |

Building towards 3: the checker's rules are written as a list of
features with stable names (`dyn-trait`, `float`, `int-u64`, ...), and
`docs/rust-subset.md` uses the same names, so that when the front end
exists its diagnostics can name the same rules and the checker can be
retired rule by rule.

## The ternary types

A new crate, `lib/rust/trynum` (name the builder's call), with no
dependencies, used by every trylobite crate including the kernel.

| Type | Range | Inside, under rustc | Under the subset compiler |
|---|---|---|---|
| `Trit` | −1, 0, +1 | `i8` | one trit |
| `Tryte` | ±9,841 | `i16` | one tryte |
| `Word` | ±(3^27 − 1)/2 | `i64` | one word |
| `DWord` | ±(3^54 − 1)/2, about ±2.9 × 10²⁵ | `i128` | two words |
| `B32` | 32-bit binary | `u32` | a word holding the value |
| `B64` | 64-bit binary | `u64` | two words |

The `i64`, `i16` and so on inside are private: code outside the crate
never sees them.

`DWord` (the owner's decision, after the builder check) holds values
known to run past a `Word` but not binary by nature: the 54-trit clock
(`time`/`timeh`, already two words in the hardware), byte and step
counters, anything `u64` held as a number. It covers every `u64` value
(2^64 is about 1.8 × 10^19). Its arithmetic follows `Word`'s rules,
overflow included. `bin/rfact` moves to `DWord` and prints up to 25!
instead of 34!; a four-word type was rejected, since `rfact` was its
only user. Under rustc its backing (`i128`, or a pair of `Word`s) is the
builder's call, measured: the translator carries `i128` as four limbs.

- **Arithmetic:** `+ - * / %`, negation, comparison, the operator traits.
  On detrytus each goes through a `detrytus.*` builtin, so the translator
  emits one instruction (`add`, `mul`, `div`, `rem`, ...) with the ISA's
  wrap. On the host the builtin is plain Rust. Division and remainder
  follow the ISA (`div` truncates towards zero, `rem` has the sign of the
  dividend), which matches Rust's `i64`.
- **Ternary operations** the ISA has and binary code does not: trit-wise
  min, max and negation, trit shifts (×3, ÷3), trit fields (`tex`,
  `tins`, which builtins exist already in detrytus `docs/rust.md`).
- **Overflow:** wrapping by default in release builds, a check that
  aborts in test builds. Explicit `wrapping_*` and `checked_*` methods
  for code that means one or the other.
- **Conversions:** from smaller to larger ternary types freely; narrowing
  only through `try_from`-style methods returning `Option`. `Word` to
  `usize` checked. `u8` to `Tryte` and `Word` freely; the reverse checked.
- **Literals:** constructor functions usable in `const` context
  (`Word::new(5)`), since Rust gives a newtype no literals. A short
  helper macro for tables may come with it if the builder finds the
  `new` calls unreadable.
- **Memory layout:** under rustc a `Word` in a struct is an `i64`, 8
  trytes in memory, as now. The subset compiler can lay it out as one
  word. Nothing on disk or in a message changes: those layouts are
  defined in trytes and words already and read through `lw`/`sw`.
- **`B32`, `B64`:** wrapping binary arithmetic, bitwise and, or, xor,
  not, shifts and rotates, on detrytus's binary operations (isa.md 7.6).
  For crypto and binary protocols only.

The kernel's `pub type Word = i64;` (`kernel/rust/trykern/src/word.rs`)
is replaced by the real type. #208's checked conversions are part of
`Word`; #208 is closed by this work.

The new builtins need `detrytus ll` support: a detrytus PR that adds
them to the translator, with tests, before the trylobite crate can use
them on detrytus. Until then the crate's detrytus build may use plain
`i64` arithmetic; behaviour is the same, only the cost differs.

## The subset (outline of `docs/rust-subset.md`)

Each feature gets a rule name, allowed / limited / forbidden, a reason,
and the replacement where forbidden. The builder writes the document;
this is the line the owner agreed:

- **Allowed:** functions, structs, enums, `match` and patterns, slices
  and arrays, references and lifetimes, `impl` blocks, monomorphised
  generics, traits with static dispatch (including associated types and
  default methods), the operator traits, closures and iterator adaptors,
  `Option`/`Result` and `?`, modules, `const` and `static`,
  `macro_rules!`, `#[derive]` for the standard derives (`Clone`, `Copy`,
  `PartialEq`, `Eq`, `PartialOrd`, `Ord`, `Debug` under review below,
  `Default`, `Hash`), `#[repr(C)]` and `#[repr(<int>)]` where layout
  matters, `unsafe` with a `SAFETY` comment, `alloc`'s `Vec`, `String`
  and `Box` of a concrete type.
- **Limited:** const generics (simple integer parameters only, as
  `trystd::sys::Words<const T: usize>` uses), `impl Trait` in argument
  and return position (builder to decide whether it is just sugar for a
  generic), procedural derives other than the standard ones (none in use
  today in trylobite's own crates).
- **Forbidden, with replacement:**
  - `dyn Trait`: generics or an enum of the cases.
  - floats (`f32`, `f64`): ternary fixed point, or a `Word` count of
    small units.
  - `format!`, `write!`, `core::fmt` machinery: trylobite's own
    formatting (`trystd`'s writers of decimal, hex and padded fields),
    added as part of the migration.
  - binary integer primitives except `u8` and `usize`: the ternary types,
    or `B32`/`B64` where binary.
  - inline assembly (none in use): an assembly file and a call, as now.
  - anything not listed: forbidden until the document says otherwise.
- **`core` and `alloc`:** measure what trylobite's crates reach in `core`
  and `alloc` today (from the translated IR, which keeps only what is
  reached). The result decides how small a core of trylobite's own the
  subset compiler will need; the measurement and its result go in the
  document. Replacing `core` is not part of this work.

## Third-party crates

trylobite uses crates.io crates for cryptography (in `trycrypto` and the
kernel): `sha2`, `chacha20`, `poly1305`, `curve25519-dalek`,
`ed25519-dalek`, `x25519-dalek`, `subtle`, `base64ct`, `hmac`, `pbkdf2`.
They use `u32`/`u64`/`u128`, heavy generics and traits, and are far
outside the subset.

- **Now:** they are exempt from the checker, listed by name in the
  subset document as a known gap.
- **Before milestone 4:** they block self-hosting, since the subset
  compiler cannot build them. They must be replaced by implementations
  in the subset (on `B32`/`B64`) or the compiler must grow to handle
  them. That choice, and the risk of rewriting cryptography, is an open
  question for the owner (below), not part of this work.

## Enforcement

- **Clippy.** A `clippy.toml` with `disallowed-types` (the binary
  integer primitives outside `trynum`, `f32`, `f64`), `disallowed-macros`
  (`format!`, `write!`, `writeln!`, `format_args!`), and
  `disallowed-methods` where a method stands for a forbidden feature.
  Clippy must run over every trylobite crate, including the programs of
  `bin/` and `sbin/`, which the build compiles through generated cargo
  projects (`tools/toolchain.py`, `tools/fs.py`); the builder works out
  how to point Clippy at them.
- **The checker.** A host-side Rust tool (in `tools/rust/`) using `syn`
  that parses every trylobite `.rs` file and reports features Clippy
  cannot express: `dyn`, float literals, the binary primitives in places
  `disallowed-types` misses (casts with `as`, literal suffixes), `asm!`,
  non-standard derives. Each report names its rule.
- **The ratchet.** A checked-in baseline (`tools/rust-subset-baseline.txt`
  or similar) lists today's violations as file, rule and count. The
  suite fails if any file's count for any rule goes up, or a new file or
  rule appears; it also fails if a count went down without the baseline
  being lowered, so the baseline always tells the truth. Lowering it is
  part of every migration PR.
- **Run in the suite.** A pytest test runs both and compares with the
  baseline, so CI and the local suite enforce it. Tests (`*_tests.rs`,
  `tests.rs`, host-only test code) are exempt; the builder lists the
  exemptions in the subset document.
- **Rule names** are shared by Clippy configuration comments, the
  checker's reports, the baseline and the document.

## The migration

Crate by crate, each its own PR, each lowering the baseline:

1. The leaves first: `tryfs` (shared with the host tool, so its host
   build must keep working), then `trystd`, `trysvc`, `tryhttp`,
   `tryssh` (not its crypto dependencies).
2. The servers: `fsd`, `ipd`.
3. The programs of `bin/` and `sbin/`.
4. The kernel.

Every migration PR keeps the suite green, measures `make benchmark`
before and after, and treats a behaviour change as a bug. The disk
format, message layouts and system call ABI do not change.

## Order of work

1. **PR 1, trylobite:** `docs/rust-subset.md`, the Clippy configuration,
   the checker, the baseline, the suite test. No code moves.
2. **PR 2, detrytus:** the builtins for `Word`, `Tryte` and `Trit`
   arithmetic and the binary operations of `B32`/`B64`, in `detrytus ll`,
   with tests. Pairs with detrytus #109.
3. **PR 3, trylobite:** the `trynum` crate, the detrytus pin bump that
   brings PR 2, the kernel's `Word` alias replaced. Closes #208.
4. **PRs 4 onwards:** the migration, in the order above.

## Done when

- `docs/rust-subset.md` is merged and linked from `docs/roadmap.md` and
  AGENTS.md.
- The suite enforces the subset, and the baseline is empty except for
  recorded exceptions and the third-party crates.
- No trylobite crate uses a binary integer primitive outside `trynum`,
  except `u8` for octets and `usize` for indexing.

## Calls made after the builder check

These were open after a builder read the design; each is settled here as
the designer's call, and the owner can overturn any of them.

- **Cost of the builtins (PR 2).** Under rustc a `Word` is an `i64`, which
  `detrytus ll` holds as two limbs, joining and splitting at each builtin.
  PR 2 therefore includes translator work, not just new externs: a value a
  `Word` builtin returns is kept as one word and only split into limbs when
  something other than another `Word` builtin uses it. If that turns out
  not to pay, the builtins fall back to plain `i64` arithmetic; behaviour
  is the same. `Word` is `#[repr(transparent)]` over `i64`.
- **`Tryte` and `Trit` backing.** Their private backing type is chosen to
  avoid the translator's 2-byte load helper (`ll$ld2`); the builder
  measures `i16` against `i32` and picks.
- **Where the range is enforced.** "Checked in tests" means
  `debug_assertions`, which holds across crates (`cfg(test)` does not). The
  detrytus build is a release build, so it wraps. Host tools and host tests
  use the same types with the same 27-trit semantics, so the host and the
  machine always agree; a value that only fits in 64 bits is a bug on both.
- **ABI and layout types.** `Word` (repr transparent) may appear in
  `extern "C"` signatures and `#[repr(C)]` structs. Integer types forced by
  an ABI the subset does not control (`main`'s `i32`, the `lw32` builtin,
  `#[link_name]` declarations) are allowed at the declaration only, under
  the rule `ffi-int`, and converted at once. `#[repr(<int>)]` on enums is
  allowed where a layout is defined in binary (rule `repr-int`); elsewhere
  enums carry no repr.
- **The cryptography boundary.** The crates.io dependencies are exempt
  entirely. Inside `trycrypto`, the files that call them are exempt per
  file and convert between `B32`/`B64` and `u32`/`u64` at the call; the
  rest of `trycrypto` and every caller of it follow the subset.
- **Checker scope.** Every `.rs` file tracked in git that builds for
  detrytus: the kernel, `lib/rust/*`, `user/rust/*`, `bin/`, `sbin/`.
  Generated cargo projects, worktrees and test files (`*_tests.rs`,
  `tests.rs`, `#[cfg(test)]` modules) are out. Host-only code
  (`tools/rust/*`, and `tryfs` code behind its `std` feature) is exempt
  from the integer rules, since host file sizes and the like are binary,
  and follows the rest.
- **`usize`.** Rust's index type stays: `len()`, indexing and index
  arithmetic in `usize` are allowed (rule `int-usize` covers only what is
  not). A `Word` reaches `usize` only through the checked conversion;
  `as usize` on a `Word` or a value read from a word is forbidden.
  `Word`-typed length helpers are the builder's call.
- **Baseline and concurrent work.** The baseline is per file and rule. A
  conflict with another PR is resolved by merging main into the branch
  (never a force push) and recounting.

## Left to the builder

- The crate's name and module layout.
- How Clippy is pointed at the generated program projects.
- The baseline's file format.
- The exact `Debug` decision: `#[derive(Debug)]` pulls in `core::fmt`;
  the builder measures whether it is used outside tests and proposes
  keeping it test-only or forbidding it.
- Whether `impl Trait` is allowed as generic sugar.
- The helper macro for `Word` literals, if any.

## Open questions for the owner

None block this work (`DWord` was settled after the builder check). One
is needed before milestone 4:

- **The cryptography crates.** Rewrite them in the subset on `B32`/`B64`
  before milestone 4, or make the subset compiler handle them? Rewriting
  cryptography risks subtle bugs; keeping them means a much larger
  compiler. Not needed for this work; needed before milestone 4.
