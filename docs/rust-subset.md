# The Rust subset

Which Rust trylobite's code may use, and why each line is drawn where it
is. Status: agreed 2026-12-06, `derive-debug` included (the owner's rule is
under that rule's section; issue #210, design in
`docs/superpowers/specs/2026-12-06-rust-subset-design.md`).
[The Rust subset, PR 1](decisions/2026-12-06-the-rust-subset-pr-1.md) and
[The guest test programs and `derive-debug`](decisions/2026-12-06-the-guest-test-programs-and-derive-debug.md)
record the rulings.

## Purpose

trylobite will build itself with its own compiler: a compiler for a
subset of Rust, written in that subset, emitting detrytus code directly
(`docs/roadmap.md`, "Rust stays, for its safety", and milestone 4). That
compiler can only be built if trylobite's Rust stays small enough for a
home-grown compiler to handle. This document is that line.

Host rustc stays the safety checker throughout. Everything in the subset
is valid Rust that rustc accepts, so the subset narrows what a compiler
must support and never removes a check. No rule here may push code
towards more `unsafe`.

What enforces it:

- **The checker,** `tools/rust/subset`: a host program that parses each
  `.rs` file with `syn` and prints one line per feature outside the
  subset, named by its rule.
- **The ratchet,** `tools/subset.py` with its baseline
  `tools/rust-subset-baseline.txt`: today's violations per file and rule,
  which may only shrink. `tests/test_rust_subset.py` runs it in the suite,
  so CI and the local suite both fail on a new violation.

Anything this document does not list is outside the subset until the
document says otherwise.

The subset governs trylobite's Rust. Code that is not Rust follows
`docs/roadmap.md`, "Which language where": Trice where Rust is a poor
fit but a compiler still beats hand assembly, and assembly only where
nothing else can work. Neither is a way around a rule here: what can be
Rust stays Rust.

## The integer rule

The 32/64/128-bit integers come from compiling for a 32-bit binary
target. They truncate words to 32 bits by accident (three bugs in #204)
and make 64-bit arithmetic run as two 32-bit halves (#207). trylobite
code uses ternary types instead:

- **`Trit`, `Tryte`, `Word` and `DWord`** for ordinary values. `Word` is
  the machine word, ±(3^27 − 1)/2; `DWord` is two words, for values known
  to run past a word but not binary by nature (the 54-trit clock, byte and
  step counters).
- **`u8`** for octets only: file contents, network data, devices.
- **`B32` and `B64`** for binary algorithms, where a binary definition
  makes a binary width unavoidable: SHA-256, the curve arithmetic, IP
  checksums, binary protocol fields.
- **`usize`** only as Rust's index type: `len()`, indexing and index
  arithmetic. A `Word` reaches `usize` through a checked conversion, never
  `as usize`.

No `u16`, `u32`, `u64`, `u128`, `i8`, `i16`, `i32`, `i64`, `i128` or
`isize` in trylobite code outside those types' own implementation.

The types exist: they are the `trynum` crate, `crates/trynum` (PR 3
of #210). On detrytus `Word`'s arithmetic, comparisons, trit-wise
`tmin`/`tmax` and trit shifts are the machine's builtins, each one
instruction on the word (detrytus docs/rust.md, "Words and the
machine"). A word argument crosses a function boundary as two binary
limbs, so the translator joins each one; a word result goes back in one
register (detrytus #123); trynum's methods are `#[inline]`, so a chain
of operations in one function fuses: `(a + b) * c - a` is the three
instructions back to back after the joins of its arguments, with no
split (22 instructions in all, `tests/test_trynum.py`). Checked operations add comparisons. On
the host the methods are plain Rust giving the same answers, edges
included.
`tests/test_trynum.py` holds the two to the same values. Nothing uses
the types yet, so `int-binary` is held at its baseline: new code may not
add to it, and the migration PRs move each crate to the types and lower
it crate by crate.

To use them:

- **A crate** depends on `trynum` by path. A program of `bin/`, `sbin/`
  or `tests/` gets it as it gets `trystd`'s companions, when its source
  names `trynum::` (`LIBRARIES` in `tools/fs.py`).
- **Overflow** wraps into the type's range in a release build, as the
  machine's `wrap` does, and aborts under `debug_assertions`; say which
  is meant with `wrapping_*` or `checked_*`. Division by zero aborts in
  every build; `checked_div` gives `None` instead. `Word`'s
  `wrapping_div` and `wrapping_rem` are the machine's `div` and `rem`,
  which trap on a zero divisor (cause +10, SIGFPE), and panic on the
  host; `Tryte`'s check the divisor first and panic on both.
- **Conversions:** widening is `From`; narrowing, and `Word` to `usize`,
  `u32`, `i32` or `u8`, is a method returning an `Option`, never a
  truncation.
- **`Debug`** for a dependent's host tests (`assert_eq!` on trynum
  values) comes from trynum's `debug` feature, enabled only under
  `[dev-dependencies]`, never `[dependencies]`, so that nothing built
  for detrytus carries a `Debug` impl (`derive-debug`, below):

  ```toml
  [dependencies]
  trynum = { path = "../trynum" }

  [dev-dependencies]
  trynum = { path = "../trynum", features = ["debug"] }
  ```

  `tools/subset.py` fails a `Cargo.toml` that enables `debug` under
  `[dependencies]`.

- **Printing** a value needs no `print!`: `tests/rtrynum.rs` writes its
  numbers digit by digit through `Word` and has no counts.
- **Floats** are `Float`, the machine's own (detrytus isa.md 7.11), one
  word each: its operations are the float instructions on detrytus and
  an exact model of them on the host (`tests/test_float.py` holds the
  two to the same answers).

The checker counts binary integer names, not misuse of `usize`: whether
an `as usize` came from a word is a question of types, which a parse
cannot answer. That part of the rule is checked by review until code is
on `Word`, whose checked conversion (`to_usize`) is the only way across.

## The rules

Every rule the checker knows, with what it counts, its standing, why,
and what to write instead. "Today" is the baseline's total at the time of
writing (entries in `tools/rust-subset-baseline.txt`, summed per rule),
last after #223 (2026-12-18).

| Rule | Counts | Standing | Why | Instead | Today |
|---|---|---|---|---|---|
| `dyn-trait` | each `dyn Trait` type, in a `Box`, a reference or anywhere | forbidden | vtables, trait objects and their coercions are a large piece of a compiler, and static dispatch says the same without them | a generic, or an enum of the cases | 0 |
| `float` | each `f32`/`f64` type and each float literal | forbidden | Rust's `f32` and `f64` are binary IEEE floats, which detrytus runs on a coprocessor device rather than its own ternary floats (detrytus `docs/rust.md`, Floating point), and trylobite does not map it (docs/kernel.md); printing them takes a seventh of the `core` items trylobite reaches (The measurement). The rule sees the source only, not what `core` brings in (`Duration::as_secs_f64`): every build passes `detrytus ll --no-binary-float`, which refuses any code that would use the coprocessor, and that is the guarantee (`tests/test_float.py`, `rsecs`) | trynum's `Float`, the machine's ternary floats; or ternary fixed point, or a `Word` count of small units | 0 |
| `int-binary` | each `i8 i16 i32 i64 i128 isize u16 u32 u64 u128` as a type, a cast, a path's first segment (`i64::MAX`) or a literal suffix (`5u32`) | forbidden | the integer rule, above | the ternary types, or `B32`/`B64` where binary | 445 in 31 files |
| `fmt-macro` | each `format!`, `format_args!`, `write!` and `writeln!`, and each `print!`, `println!`, `eprint!` and `eprintln!` | forbidden | the `core::fmt` machinery behind them is the largest module of `core` that trylobite reaches | `say!`, `sayln!`, `esay!` and `esayln!` (Printing, below) | 0 |
| `core-fmt` | each path through `core::fmt`, `alloc::fmt` or `std::fmt`, `use` items included, and each path that starts with a name a `use` binds to that module or to an item in it (`fmt::Result` after `use core::fmt;`) | forbidden | as `fmt-macro`: a `Display` impl or a `fmt::Write` bound pulls in the same machinery | as `fmt-macro` | 0 |
| `derive-debug` | each `Debug` in a `#[derive(...)]` | `Debug` only in the host test build, as `#[cfg_attr(test, derive(Debug))]`; a plain derive is outside the subset | `Debug` is `core::fmt`; see `derive-debug`, below | `#[cfg_attr(test, derive(Debug))]` on the type; never a plain derive | 0 |
| `derive-nonstd` | each derive other than `Clone Copy PartialEq Eq PartialOrd Ord Debug Default Hash` | limited: none allowed today | a procedural derive is a host program the compiler would have to run | write the impl by hand; a derive that earns its place is added here and to the checker | 0; a derive inside `cfg_attr` is not seen (Exemptions) |
| `asm` | each `asm!`, `global_asm!`, `naked_asm!` | forbidden | none is in use, and assembly already has a home | an assembly file and a call, as now | 0 |
| `const-generic` | each const generic parameter whose type is not `usize` | limited: `usize` parameters only | simple integer parameters (`trystd::sys::Words<const T: usize>`) are cheap to compile; anything wider brings const evaluation of arbitrary types | a `usize` parameter, or an ordinary argument | 0 |
| `alloc-other` | each use of `BTreeMap BTreeSet VecDeque BinaryHeap LinkedList Rc Arc Cow HashMap HashSet` as a type or path segment | forbidden | the subset keeps `alloc`'s `Vec`, `String` and `Box` of a concrete type; each further collection is a library the compiler must build and trylobite must keep | a `Vec` (sorted, with a binary search, for a map), a `Box`, or a structure of the crate's own; `Arc` only where threads share ownership (Recorded exceptions) | 30 in 9 files |
| `async` | each `async` fn, block or closure, and each `.await` | forbidden | generators and their state machines are compiler work nothing in trylobite needs | blocking calls and explicit state, as the servers do now | 0 |
| `union` | each `union` item | forbidden | none is in use, and reading one is `unsafe` | an enum, or an explicit conversion of bytes or words | 0 |
| `unsafe-no-safety` | each `unsafe` block, fn or impl without a line containing `SAFETY` on its own line or in the 3 lines above | limited: `unsafe` with a `SAFETY` comment | the comment says why the operation is sound, which is what a reviewer checks | the same `unsafe`, with `// SAFETY:` and the reason | 47 in 13 files |

Notes on what the rules count:

- **Macros.** Macro invocations and `macro_rules!` bodies are not
  parsed, since their tokens need not be Rust. Their tokens are scanned
  for the binary integer and float names and literals only, because
  `vec![0u32; 4]` is as much a `u32` as a `let`. A literal after a lone
  `.` is a tuple index (`x.0.1`), not a float; one after a range's `..`
  is a literal again (`0.0..1.5`). The ABI-forced positions (Exemptions)
  hold in a macro body too: the scan follows `extern ... fn` up to the
  body, takes an `extern { ... }` block as declarations, and skips
  `#[...]`, so `trystd`'s `main!` and its `extern "C" fn main() -> i32`
  do not count.
- **The panic family's messages are not counted,** a known gap.
  `panic!`, `assert!`, `assert_eq!`, `assert_ne!`, `debug_assert!` and
  `unreachable!` with a format string build `format_args!` as `format!`
  does, but `fmt-macro` does not name them. At run time the message is
  never formatted (panics abort first); the compile-time dependency on
  `core::fmt` remains. Outside test code there is one today, in `tryfs`'s
  host-only `mem.rs` (line 147), and none in target code. Review catches
  new ones until the checker counts them.
- **The `print!` family is counted by name.** `trystd` had its own
  `print!`, `println!`, `eprint!` and `eprintln!` until #223, which
  expanded to `format_args!` inside `macro_rules!` bodies the checker
  does not parse for macro names, so `fmt-macro` counts the four names
  themselves. A build script's `println!` is std's, and reaches
  `core::fmt` as surely as a `write!` does: it counts the same way.
- **`unsafe extern` blocks** are declarations, not unsafe operations, so
  `unsafe-no-safety` does not count them or the `unsafe fn` inside them.
  Their callers are counted.
- **Rules the design named but the checker folds in.** The design spoke
  of `ffi-int`, `repr-int` and `int-usize`. The first two are positions
  where `int-binary` is not counted (Exemptions); the third is the part
  of the integer rule left to review, above.

## Allowed without a rule

Nothing counts these; they are the subset:

- functions, structs, enums, `match` and patterns;
- slices and arrays, references and lifetimes;
- `impl` blocks, and generics, monomorphised;
- traits with static dispatch, including associated types and default
  methods, and the operator traits;
- `impl Trait` in argument and return position: it is sugar for a
  generic parameter (argument) or a single concrete type (return), both
  monomorphised, so it costs the compiler no more than the generics it
  already handles;
- closures and iterator adaptors;
- `Option`, `Result` and `?`;
- modules, `const` and `static`, `macro_rules!`;
- `#[derive]` for `Clone`, `Copy`, `PartialEq`, `Eq`, `PartialOrd`,
  `Ord`, `Default` and `Hash` (`Debug` only for host tests, below);
- `#[repr(C)]` where a layout matters, and `#[repr(<int>)]` on an enum
  whose layout is defined in binary;
- `unsafe`, with a `SAFETY` comment;
- `alloc`'s `Vec`, `String` and `Box` of a concrete type.

## Printing

Programs print without `core::fmt` through `trystd::io::Line`, a line
on the stack written at once, and four macros that only sequence its
`emit` calls (#221):

```rust
sayln!("total ", n);                       // standard output, a newline after
esayln!("wc: ", name, ": ", &e);           // standard error; e: io::Error
say!(line; Pad0(minutes, 2), ":");         // onto a Line of the caller's
```

What `emit` takes is a piece (`io::Piece`): `&str`, `&[u8]`, `usize`
(the only binary integer piece, so a bare literal is one), `Word`, `Tryte`,
`Trit`, `B32` in decimal, `Float` as its shortest decimal, `&io::Error`, and the format values of
`io::form`, which stand for format strings: `Pad0(piece, width)`
(`{:0width}`), `Right` and `Left` (`{:>width}`, `{:<width}`), `Tern`
and `Hept` (balanced ternary and balanced base 27, for words), `Hex`
and `Oct` (for `B32` only), `Millis` (a `Duration`) and `Octet` (one
raw byte, since `u8` is not a piece). A type of a program's own
implements `Piece`. A crate that must run `cargo test` on the host
cannot depend on trystd, whose language items meet std's there, so it
writes to an `FnMut(&[u8])` instead, as `Word::write_decimal` does
(`tryhttp`'s `http_date`, `ConfigError::write_message`).

`trystd` has no `print!` family, `write_fmt` or `Display` impls since
#223: `say!` and its kin are the only way it prints.

## `derive-debug`

`#[derive(Debug)]` writes a `core::fmt::Debug` impl, so every use is a
dependency on the formatting machinery the subset otherwise forbids. The
design left the call to the builder: keep it for tests only, or forbid
it.

What it costs today:

- **49 derives in 14 files** (the baseline), most in `trystd` (`fs.rs` 10,
  `net.rs` 8), the rest in `tryhttp` and `bin/sh`.
- **No code at run time.** Not one `Debug` impl of a trylobite type
  survives pruning in any of the 67 translations measured (The
  measurement), and none of the 57 `fmt` functions those translations
  keep is reached from one. Panics abort before they format
  (`-Cpanic=immediate-abort`), so `.unwrap()` on a `Result` does not
  reach its error's `Debug` at run time either.
- **But a compile-time bound.** `Result::unwrap` and `Result::expect`
  need `E: Debug` whatever pruning later does, and so do `{:?}` and
  `assert_eq!`. The subset compiler builds crates, not pruned programs,
  so every such bound needs `core::fmt::Debug`, `Formatter` and its
  builders.

**The audit.** To see which derives non-test code needs, every one of
the 58 the baseline then counted was removed and every non-test target
built (2026-12-06, after the print-family change; one of the 58 was in
`tryfs`'s `power.rs`, test code the scope has since left out): the kernel, fsd, ipd, the host disk tool
(`tools/rust/tryfs`, `cargo check`) and all 64 programs through
`tools/fs.py`'s `rust_ir`. The kernel, the servers and the host tool
built at once. The programs failed in one place only: `trystd`'s
hand-written `impl fmt::Debug for io::Error` (`io.rs`, line 175) formats
`io::ErrorKind` with `{:?}`. With that one derive put back, all 64
programs built. So 56 of those 57 derives served only tests (`tryfs`'s 8
have since moved to `cfg_attr`, #220); the one that does not is
`io::ErrorKind`'s, held up by `io::Error`'s `Debug`.

The hand-written impls are the same problem under another rule
(`core-fmt` counts their `fmt::` paths). There are two outside tests:
`io::Error`'s, which every `.unwrap()` or `.expect()` on an `io::Result`
needs, and `sync.rs`'s `impl fmt::Debug for PoisonError<T>`, which
`LOCK.lock().unwrap()` (`thread.rs`, lines 87 and 94) needs.

**The rule (the owner, 2026-12-06).** `Debug` may exist only in the
host test build. Write it as `#[cfg_attr(test, derive(Debug))]` on the
type where it is defined, so `cargo test` gets it and nothing trylobite
builds does; a plain `derive(Debug)` is outside the subset, and so is any
`Debug` in code trylobite builds and runs, including its own test
programs: the guest test programs (`tests/*.rs`) are in scope and follow
the subset like any other program.
A crate whose types other crates' host tests compare (`trynum`) may write
`#[cfg_attr(any(test, feature = "debug"), derive(Debug))]`, with
dependents enabling `debug` only in `[dev-dependencies]`, so that `Debug`
still exists in host test builds only.

1. The 56 derives that only tests need become
   `#[cfg_attr(test, derive(Debug))]`, each in its crate's migration PR,
   or go where no test compares the type with `assert_eq!`. Host test
   code is exempt from the subset, so `assert_eq!` keeps its printed
   values where they help.
2. The three outside test code go when the `unwrap()` and `expect()`
   calls that need them are replaced: `io::ErrorKind`'s derive, and the
   hand-written `Debug` impls of `io::Error` and `PoisonError`. Under
   `immediate-abort` those calls never print anything, so a `trystd`
   helper that aborts on `Err` without the bound (or a `match`) replaces
   them with no change in behaviour. `core-fmt` reaching zero needs the
   same replacement, so this is not extra work.

The checker needs one change for this: it counts a plain
`#[derive(Debug)]` but does not look inside `cfg_attr` at all, so it
should count a `Debug` under any `cfg_attr` condition other than exactly
`test`. Until then review catches a `cfg_attr` with another condition,
and `derive-debug` is held at its baseline like the others.

## Exemptions

- **Host test code.** Files named `tests.rs` or `*_tests.rs`, and files
  under a `tests/` directory inside a crate, run under `cargo test` on the
  host and are not checked. Nor is a module file whose
  `mod NAME;` declaration is gated on a condition that holds only in
  tests, `test` or an `all(...)` with `test` among its terms (`tryfs`'s
  `power.rs`, under `#[cfg(all(test, feature = "std"))]`), or the modules
  under it; `any(test, ...)` and `not(test)` hold outside tests and are
  checked. Inside a file, items and blocks under `#[cfg(test)]` or
  `#[test]` are skipped. That skip covers items and blocks only:
  `#[cfg(test)]` on a struct field, an enum variant, a match arm or a
  statement is not seen, and that code is counted. Inside a file the
  condition must be exactly `test`: `all(test, ...)`, `any(...)` and
  `not(...)` are not understood there.
- **Guest test programs are in scope.** The suite's own programs,
  `tests/*.rs` at the top of the repository (32 today: each has a `main`,
  none is gated on `cfg(test)`, and `tools/fs.py` builds them for
  detrytus), run inside the system, so they follow the subset like `bin/`
  and `sbin/`. `tools/subset.py` picks them by path, `tests/NAME.rs`; a
  `tests/` directory inside a crate stays host test code, above. A guest
  program's module directory, `tests/NAME/` beside `tests/NAME.rs`, is
  built into the program too (`tools/fs.py`), so it is in scope; a
  `tests/DIR/` with no `tests/DIR.rs` is not.
- **Derives inside `cfg_attr`.** The checker reads `#[derive(...)]` only;
  a derive written as `#[cfg_attr(..., derive(...))]` is not seen by
  `derive-debug` or `derive-nonstd`, whatever the condition. Use it only
  as `#[cfg_attr(test, derive(...))]`, for tests; review catches the
  rest until the checker learns it.
- **Host-only code.** `tools/rust/*` is outside the checker's scope (it
  covers `kernel/rust`, `crates`, `lib`, `servers`, `bin`, `sbin`,
  `tools/fsbench`, the guest program `make fsbench` runs, and the guest
  programs `tests/*.rs`).
  Inside the scope, items under exactly `#[cfg(feature = "std")]`, the
  host build of `tryfs`, are exempt from `int-binary` only, since host
  file sizes and the like are binary; floats, `dyn` and the rest still
  count there. Two files are host-only as a whole, so `EXEMPT` in
  `tools/subset.py` exempts them from `int-binary` and the other rules
  count there: `crates/trystd/build.rs`, a cargo build script, and
  `crates/tryfs/src/mem.rs`, which `tryfs`'s `lib.rs` declares under
  `#[cfg(feature = "std")]` (the checker sees the gate on items inside a
  file, not on a `mod` declaration in another).
- **ABI-forced positions.** Where an interface the subset does not
  control fixes the integer type, `int-binary` is not counted: items in
  `extern` blocks (`#[link_name]` declarations, the `lw32` builtin),
  `extern "C" fn` signatures (not their bodies), `extern` function
  pointer types, and the arguments of `#[repr(...)]`. Convert to a
  subset type at once.

  The `extern "C" fn` exemption is wider than the design's ABI call: it
  covers any `extern "C" fn` definition, including the ones trylobite
  defines for its own assembly to call, whose integer types trylobite
  chose. These 26 definitions have an `i32` in their signatures that no
  rule counts; they are review items for the kernel
  and `trystd` migration PRs:

  - `kernel/rust/trykern/src/desc.rs`: `rk_sys_read` (line 140),
    `rk_sys_write` (146), `rk_sys_iocall` (152), `rk_desc_ended` (374),
    `rk_desc_inherit` (400);
  - `ipc.rs`: `rk_sys_send` (47), `rk_sys_recv` (72), `rk_sys_call` (86),
    `rk_sys_receive` (129), `rk_sys_reply` (378), `rk_sys_copyin` (394),
    `rk_sys_copyout` (404), `rk_sys_notify` (417), `rk_ipc_ended` (454);
  - `mm.rs`: `rk_take_page` (163), `rk_spawn_init` (483), `rk_fault`
    (764);
  - `names.rs`: `rk_sys_lookup` (80), `rk_srv_ended` (163);
  - `procinfo.rs`: `rk_sys_sleep` (114); `sched.rs`: `rk_stuck` (251);
    `signal.rs`: `rk_signal` (370); `syscall.rs`: `rk_syscall` (32);
    `wait.rs`: `rk_sys_wait` (32);
  - `crates/trystd/src/lib.rs`: `main` in the `main!` macro (110);
    `crates/trystd/src/signal.rs`: `entry` (128).

  So an empty `int-binary` baseline for a crate will not prove it has no
  binary integers: these signatures have to be read.
- **The cryptography files.** Three files call crates.io cryptography
  crates directly and convert at their interface, so they are exempt
  from `int-binary` (`EXEMPT` in `tools/subset.py`):
  `kernel/rust/trykern/src/random.rs`, `crates/trycrypto/src/lib.rs`
  and `crates/trycrypto/src/password.rs`. So is `lib/tryst-password.rs`,
  which hands the last one's bytes and lengths to Tryst. The rest of `trycrypto`, and
  every caller of it (`tryssh` included), follows the subset.
- **The crates.io crates,** a known gap. `sha2`, `chacha20`, `poly1305`,
  `curve25519-dalek`, `ed25519-dalek`, `x25519-dalek`, `subtle`,
  `base64ct`, `hmac` and `pbkdf2` are not in the tree and not checked.
  They use binary integers, heavy generics and traits, far outside the
  subset. They block self-hosting: before milestone 4 they must be
  rewritten in the subset on `B32`/`B64`, or the subset compiler must
  grow to build them. That choice is open for the owner.

An exemption is added in `tools/subset.py` with a reason and listed here.
A count in the baseline is raised by hand only with the reason stated in
the pull request, where review sees it; otherwise fix the code, or add
an exemption.

## The ratchet

```sh
uv run python tools/subset.py            # compare the tree with the baseline
uv run python tools/subset.py --update   # lower the baseline after a fix
uv run python tools/subset.py --init     # write a baseline; refused when one exists
```

The baseline has one line per file and rule, `PATH<TAB>RULE<TAB>COUNT`.
The check exits 0 when every count matches, 1 when any differs, and 2
when the checker cannot run, a file does not parse (the message names
its line and column), or the baseline is missing or has a line that is
not `PATH<TAB>RULE<TAB>COUNT` (the message names the line). The suite runs it
as `tests/test_rust_subset.py::test_the_tree_is_within_its_baseline`.

**Reading a failure.** Each line names a file, a rule, the count found
and the baseline's:

```
sbin/httpd/main.rs: fmt-macro: 23, baseline 22: outside the Rust subset (docs/rust-subset.md)
```

means the change added a `format!`, `write!` or `eprintln!` to
`sbin/httpd/main.rs`. Run the checker on the file to find the line:

```sh
cargo run --release --quiet --manifest-path tools/rust/subset/Cargo.toml -- sbin/httpd/main.rs
```

It prints `FILE<TAB>LINE<TAB>RULE` for every violation. Write the code
the "Instead" column gives. A new file or rule that is not in the
baseline at all reads the same way, with `baseline 0`.

```
sbin/httpd/main.rs: fmt-macro: 21, baseline 22: lower the baseline (uv run python tools/subset.py --update)
```

means the change removed one: good, and the baseline has to say so, or
the next change could add one back unnoticed. Run `--update` and commit
the lowered baseline with the change. `--update` only lowers counts and
drops entries that reach zero, printing each as
`sbin/httpd/main.rs: fmt-macro: 22 -> 21`; it refuses when anything is over
the baseline.

A count in the baseline is raised by hand only with the reason stated in
the pull request, where review sees it. Otherwise, if a violation is
right, the rule is wrong for that place: say why in an exemption and
here.

**Recorded exceptions.** What the libraries and programs keep in the
baseline after #223, and why (the plans,
`docs/superpowers/plans/2026-12-08-trystd-migration.md` and
`docs/superpowers/plans/2026-12-10-programs-trynum.md`):

- **`Arc`, for good** (`alloc-other`): `trystd`'s `sync.rs` (1) and
  `thread.rs` (3), and `tryssh`'s `transport.rs` (6). Threads that
  share a value need its reference count; written by hand it would be
  more `unsafe`, which the subset never asks for. `Arc` is allowed
  where threads share ownership, and nowhere else (ruling 7, agreed by
  the owner 2026-12-08); a new use is a decision for the owner. The
  programs whose threads share a value keep theirs for the same reason
  (#223, decision 6): `ssh` (4), `sshd` (6),
  `httpd` (3, the cache's bodies since #293), `rthreads` (2), and the tests `rclone` (2) and
  `rstd` (3).
- **`trystd`'s own binary values** (`int-binary`, 103 in 11 files).
  Every binary form that had a word twin went in #223, the word forms
  took std's names, and the library's calls went through trysys (PR 8b).
  What is left is binary where it meets a binary interface or keeps a
  binary value inside: `main`'s `i32` exit code (`lib.rs`,
  `process.rs`), a descriptor or error number kept as an `i32` (`io.rs`,
  `fs.rs`), IPv4 addresses and ports (`net.rs`), the futex's lock word
  (`sync.rs`), signal sets as bits (`signal.rs`), the start code's `u32`
  sleep (`thread.rs`, #223 decision 19), the process number cache
  (`sys.rs`), `os::State`'s number (`os.rs`), and `Utc`'s calendar,
  worked out in an `i64` (`time.rs`). A few are public with no word form
  yet: `io::is_terminal`, `io::terminal_size_of`,
  `io::Error::raw_os_error`, `os::State::from_raw` and `State::Other`,
  `Ipv4Addr::to_bits` and `from_bits`, and `sys::Server::new`'s
  protocol. Each is a change of its own; none is kept for good.

**A merge conflict in the baseline.** When this branch and another both
touch the baseline, merge main into the branch (never force-push) and
resolve the conflict by taking either side whole, then run `--update`.
Both sides only lowered counts, so the merged tree is at or under each,
and `--update` brings the file down to it. If the check still reports a
count over the baseline, one side raised it by hand, and that raise
needs its reason in this pull request too.

## The `core` and `alloc` measurement

What of Rust's `core` and `alloc` trylobite's code reaches today, as a
measure of how small a core of its own the subset compiler would need.
A one-off, 2026-12-06, on this branch; no tool is committed for it.
The file server was Rust then; it has been Tryst since 2026-12-22
([The Rust fsd removed](decisions/2026-12-22-the-rust-fsd-removed.md)),
so the script below would now have to leave it out of its
servers' loop, since `server.rust_ir` takes only a `RustServer`.

**Method.** The pinned toolchain (rustc 1.100.1, `rust-toolchain.toml`)
and detrytus at `detrytus.rev` (e94591b). The LLVM IR of every Rust
program of `bin/` and `sbin/` (64), the kernel and both servers (fsd,
ipd) came from the functions the build itself uses (`rust_ir` in
`tools/fs.py`, `tools/kernel.py` and `tools/server.py`), and each set
was pruned to what its entry reaches. Programs are pruned from `main`,
which is `detrytus ll`'s default root and what the build translates
from; the script names it with `--root main` only to share one call:

```sh
uv run python - OUT <<'EOF'
import subprocess, sys
from pathlib import Path
sys.path.insert(0, "tools")
import fs, kernel, server
out = Path(sys.argv[1]); out.mkdir(exist_ok=True)
def prune(name, ir, roots):
    cmd = ["detrytus", "ll", "--prune"]
    for r in roots:
        cmd += ["--root", r]
    subprocess.run([*cmd, *map(str, ir), "-o", str(out / f"{name}.ll")], check=True)
ir = kernel.rust_ir()
prune("kernel", ir, kernel.roots(ir[0]))
for name, srv in server.SERVERS.items():
    prune(name, server.rust_ir(srv), [srv.entry])
with fs.rust_lock():
    for src in sorted([*Path("bin").glob("*/main.rs"), *Path("sbin").glob("*/main.rs")]):
        prune(f"{src.parent.parent}_{src.parent.name}", fs.rust_ir(src), ["main"])
EOF
```

The symbols are Rust v0 mangling (`_R...`). Each function defined in a
pruned module was put in the crate its code comes from: the root of the
item's path, of the impl's path for an impl's method (`M`, `X`), or of
the trait's path for a default method (`Y`). `rustc-demangle`'s output
drops impl paths, so a small v0 parser and a counting script did this.
Both were scratch, run once, and are not in the tree; the rules above
are all they did. The module is the
path's second segment (`core::slice::...` is `slice`). An *instance* is
one monomorphised function; instances in different builds are one when
their symbols match with the crate hashes taken out. An *item* is one
source function: its path, with impl blocks told apart, generic
arguments and closures folded in.

**What it misses.** Only functions that survive as functions are
counted. What rustc inlined into trylobite's own functions (most of
`Option`, `Iterator`'s adaptors, slice indexing) is in their bodies and
not counted, yet the subset compiler needs its source just the same. So
these are a floor. The counts for `ssh`, `sshd`, `ssh-keygen`, `passwd`,
`login`, `su` and the kernel include what the crates.io cryptography
crates reach.

**Per translation** (functions from `core`, from `alloc`, and all
defined), as counted then: `login`, `passwd`, `su`, `vi`, `sh` and
`date` have since moved to Tryst.

| | core | alloc | all |
|---|---:|---:|---:|
| kernel | 19 | 0 | 254 |
| fsd | 13 | 0 | 161 |
| ipd | 1 | 0 | 61 |
| sbin/sshd | 147 | 85 | 614 |
| bin/ssh | 129 | 69 | 534 |
| bin/passwd | 72 | 34 | 211 |
| bin/ssh-keygen | 63 | 46 | 292 |
| sbin/httpd | 63 | 50 | 236 |
| bin/login | 59 | 45 | 228 |
| bin/su | 58 | 45 | 220 |
| bin/rsqrt | 49 | 0 | 69 |
| bin/sh | 49 | 46 | 308 |
| sbin/fsck | 37 | 48 | 151 |
| sbin/ntpd | 37 | 21 | 129 |
| bin/fetch | 36 | 20 | 113 |
| sbin/svctl | 35 | 35 | 149 |
| sbin/ntpctl | 32 | 17 | 89 |
| bin/vi | 28 | 31 | 125 |
| sbin/svcd | 27 | 44 | 150 |
| bin/rsort | 26 | 18 | 76 |
| bin/date | 25 | 10 | 68 |

The other 45 programs reach between 0 (`fail`, `spin`) and 22 functions
of `core` and between 0 and 22 of `alloc`; 25 of them reach no `alloc`
function at all.

**The union** across all 67 translations:

- **`core`: 411 instances, 179 items.**
- **`alloc`: 219 instances, 86 items.**

The largest modules, by items: `core::fmt` 39, `core::str` 35,
`core::slice` 34, `core::num` 23, `core::iter` 19; `alloc::vec` 30,
`alloc::raw_vec` 18, `alloc::collections` 10, `alloc::string` 9. By
instances, `core::ptr` leads with 114, every one of them drop glue
(`drop_in_place` for a type), then `core::iter` 57, `core::slice` 55,
`core::fmt` 55 and `core::str` 46; `alloc::raw_vec` has 82, 56 of them
`grow_one` for one element type each.

Nearly every translation reaches `copy_from_slice` (64 of 67) and
`memchr` (61); `str::from_utf8` 53; `Vec`'s growth and freeing about 35.

**`fmt`.** 21 of the 67 translations reach `core::fmt` or `alloc::fmt`;
the kernel, fsd and ipd do not. The union holds 57 `fmt` instances (41
items). All 57 exist only because of `fmt-macro` uses (the `print!`
family included) and `core-fmt` uses: panics abort
without formatting, and no `fmt` function is reached from a `Debug`
impl, so `derive-debug` accounts for none of them. The entry points are
`trystd::io::_eprint` and `Write::write_fmt` (behind `eprintln!` and
`write!`), `trystd`'s `Display` impls, and `format!` in `httpd`, `ntpd`,
`ntpctl`, `tryfs::check` (fsck) and `trycrypto::password`.

**Floats.** All 23 items of `core::num` are float formatting (Grisu and
Dragon, with their big-number arithmetic), and 2 more in `core::fmt`
print floats. One program reached them: `bin/rsqrt`, which since #263
prints the machine's own floats (trynum's `Float`), so none does now.

**What this means for a core of trylobite's own.** It is small. The
whole of what trylobite reaches, today and with the subset still
unenforced, is under 270 items of `core` and `alloc` together. Of `core`'s
179, the 62 behind formatting and floats (35%) go as `fmt-macro` (the
`print!` family included), `core-fmt` and `float` reach zero, which
leaves about 117: string and slice searching, UTF-8 checking, the slice
sort (9 items of `core::slice::sort`, from `sort` and `rsort`), the
iterator adaptors that were not inlined, and drop glue, which the
compiler generates rather than takes from a library. `alloc`'s 86 are
mostly `Vec`'s growth; its B-tree (10 items) goes with `alloc-other`.
What survives as functions is about 200 items once formatting, floats
and the B-tree go. How much the inlined code adds is not measured; that
wants a count before optimisation, such as rustc's MIR or an
unoptimised build. It is enough to say the core is small, not yet how
small.

## Clippy

The design planned Clippy's `disallowed-types` and `disallowed-macros`
alongside the checker. PR 1 leaves Clippy out:

- the pinned toolchain is `profile = "minimal"`, which has no Clippy;
- Clippy would have to run per crate for the riscv target with
  `-Zbuild-std`, which is slow inside the suite;
- it cannot see the programs of `bin/` and `sbin/`, which the build
  compiles through generated cargo projects (`tools/fs.py`), without
  extra plumbing;
- one mechanism is one source of truth: the checker counts the types
  and macros the planned lints named (the binary integers, floats,
  `format!`, `write!`, `writeln!`, `format_args!`), and the `print!`
  family besides. It is weaker where a lint sees types: a method that
  stands for a forbidden feature (`disallowed-methods`) or a binary
  integer reached through a type alias is not caught by name.

A later PR may add a `clippy.toml` for editors, as a convenience; the
checker stays the authority.

## Towards the compiler's front end

The rule names are a contract. The checker prints them, the baseline is
keyed on them, and this document is organised by them. When the subset
compiler's front end exists (roadmap milestone 4), its diagnostics name
the same rules, and whatever it accepts is in the subset. The checker is
then retired rule by rule, as the front end takes each over, and the
baseline with it. A rule is renamed or split only with a change to the
checker, the baseline and this document together.
