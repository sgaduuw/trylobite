# Programs in Tryst, PR 1: the process target and four tools

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** a directory of `bin/` or `sbin/` whose main file is `main.tst` builds as a trylobite program, and `echo`, `wc`, `head` and `touch` are such programs, passing the guest tests that cover their Rust today.

**Architecture:** `detrytus tryst -S --section prog` already writes code with no start code of its own. A start file (`lib/tryst-start.s`) places it at `V_USER` and calls it. A small library without a heap (`tryst/trystd`) gives programs their arguments, files, output and error texts. No detrytus change is needed.

**Branch:** `feat/tryst-programs`, cut from `feat/fsd-in-tryst` at 393160d, which moves the detrytus pin to cf07c39. This needs that pin or a later one. Rebase onto main once that branch merges; open no PR before then.

## Owner's decisions (2026-12-22)

The owner accepted all three as recommended:

1. **Scope.** The stage 3 design (detrytus `docs/superpowers/specs/2026-12-21-tryst-stage-3-design.md`, Non-goals) says no programs move but `sort`, `grep` and `ls`. This plan moves four more, early. *Decided: yes.* Part 2 needs the start code, the system layer and `main.tst` support anyway, and gets them already proven. The tryst session must be told before Task 1, so that both do not write them.
2. **The Rust copies.** *Decided: they stay in the tree for this PR, and `main.tst` wins where a directory has both.* The cost: from then on nothing builds those four `main.rs`, so they can go stale. Remove them in a follow-up once part 2 lands.
3. **Panic messages.** A Rust program that panics ends with `RUST_PANIC` and says nothing. *Decided: a Tryst program writes the message to standard error first, then ends with the same code.*

## What is known, and how

Measured 2026-12-22 on detrytus cf07c39, in a scratch directory, on a copy of a disk built 2026-12-14:

- `echo` and `wc` written in Tryst ran in the guest and gave the Rust programs' output for plain arguments, one file, a pipe, and text with `é` and `€`.
- `touch`'s two calls worked: a new file was made, and an old file's time was set to now.
- A program can use a crate that itself uses another crate (`trystd` using a generated `layout`).
- `.include` takes absolute paths, so the generated host file can sit in a temporary directory.
- A root function called `main` is refused when it takes parameters. So the entry is `run`.
- Program files: `echo` 560 trytes (Rust 2,934), `wc` 1,310 (Rust 8,876). **Not a like-for-like figure:** the scratch `wc` had no total line and no error texts. Task 6 measures the real ones.

Not tested: signals during a call, `head`, speed, and the test suite with these programs in it.

**Corrected while implementing:** this plan first said the suite could not run on the laptop it was written on. It can: the Rust installed there is the version `rust-toolchain.toml` pins, with its `src`, and a detrytus built at the pinned commit only has to be on the PATH.

## Constraints

- No heap, no `Show`, no formatting beyond decimal numbers. Part 2 brings those, and replaces the output helpers here. Keep them small enough to throw away.
- Every shared number comes from `include/layout.s`. None is written again in Tryst.
- Output, error text and exit codes are the Rust programs', byte for byte. No existing test is edited to pass, except the source-listing tests Task 1 names.
- Each `unsafe` block carries a `// SAFETY:` comment.
- Out of scope: every other program, any change to `crates/`, the kernel, the servers or `tryst/tryfs` and `tryst/fsd`, and any speed work.
- Judge each check by its exit status, run on its own, never through a pipe.

## Who builds a name, and who accepts it

| Thing | One place that decides |
|---|---|
| Which main file a program directory has | `fs.program_sources` (Task 1), called by the Makefile and `tests/kernel.py` |
| Which suffixes are program sources | `fs.PROGRAM_SUFFIXES` (Task 1), used by `put` and the tests |
| The layout module's text | `fs.layout_module` (Task 2), called by `tools/layout-tst` and `assemble` |
| The entry's symbol, `prog$run` | `fs.TRYST_PREFIX` in `tools/fs.py`, and `lib/tryst-start.s`, held together by Task 2's test |

## Cases the tests must cover

| Dimension | Values |
|---|---|
| Input | none named (standard input), one file, two or more, one missing among good ones |
| Input size | empty, under one read (243 trytes), exactly 243, over it |
| Text | ASCII, `é` and `€`, no newline at the end |
| Output | console, pipe, a line longer than the output buffer |
| Failure | missing file, a directory, no permission, a path past `PATH_MAX` |

## Task 1: one rule for which file is a program's main file

**Files:** modify `tools/fs.py`, `Makefile`, `tests/kernel.py`, `tests/test_no_stray_programs.py`, `tests/test_prebuild.py`; test in `tests/test_program_sources.py` (new).

**Interface:** `PROGRAM_SUFFIXES = (".tst", ".rs", ".tc", ".s")`, in order of preference. `program_sources(home: Path) -> list[Path]` gives one main file for each directory of `home` that has one, sorted by path as text. A new command, `tools/fs.py programs DIR`, prints them one a line, relative to the repository.

- [ ] Write the failing tests, over a temporary directory: `main.tst` wins over `main.rs` beside it; a directory with no main file gives nothing; the order is by path; no directory appears twice.
- [ ] Run them and see them fail.
- [ ] Implement. `kernel.bin_sources` calls it for `bin` and `sbin`. The Makefile's `PROGRAMS` and `SYSTEM` become `$(shell tools/fs.py programs bin)` and `... sbin)`. `MODULES` also takes `*.tst`, and `SOURCES` also takes `tryst/trystd`. `put`, `own_sources` and the two source-listing tests use `PROGRAM_SUFFIXES`.
- [ ] Check that nothing else changed: the list of programs from `make -n disk` before and after is the same, as no `main.tst` exists yet.
- [ ] Commit: `build: one rule for which file is a program's main file`.

## Task 2: build a `.tst` program

**Files:** create `lib/tryst-start.s`, `lib/tryst-sys.s`, `tryst/trystd/lib.tst`; modify `tools/fs.py`, `tools/layout-tst`; test in `tests/test_tryst_programs.py` (new), with `tests/tstargs.tst` (new).

**`lib/tryst-start.s`:** `.section program, V_USER, V_USER`; `.gp USER_GP`; `_start` calls `prog$run` with `a0` = argc and `a1` = argv as `spawnw` left them, then ends the process with its result through `SYS_EXIT`. It includes `tryst-sys.s` and `fs.s`.

**`lib/tryst-sys.s`:**

- `tst_sys(n, a, b, c, d, e)`: system call `n`, its `a0` as the result, made again after `E_INTR` from `t0` to `t5`. Same shape as `fs_syscall` in `servers/fsd/fs_tryst.s`, without the six words at `tp`, which no program here reads. Keep the comment on why `a1` to `a5` cannot be reused.
- `tryst_panic(msg, len)`: writes the message and a newline to descriptor 2, then exits with `RUST_PANIC` (decision 3).

**`tools/fs.py`:** `assemble` gains a `.tst` branch. In its temporary directory it writes `layout.tst` (`layout_module(L)`, moved here from `tools/layout-tst`), runs

```
detrytus tryst SOURCE --crate layout=WORK/layout.tst \
    --crate trystd=ROOT/tryst/trystd/lib.tst --section prog -S -o WORK/body.s
```

then writes a host file that includes `include/layout.s`, `lib/tryst-start.s` and `body.s`, and assembles that. `_BUILD_INPUTS` gains `tryst/trystd` and `tools/fs.py` stays in it, so a library change rebuilds every program.

- [ ] Write the failing tests:
  - `tests/tstargs.tst` exits with its argument count; the guest reports the right code for none, one and three arguments.
  - A program that panics (index out of bounds) writes `index out of bounds` to standard error and exits with `RUST_PANIC`, read from `fs.L`.
  - `build_key` changes when a file of `tryst/trystd` changes.
  - A `.tst` that does not compile raises `FsError` holding the compiler's `file:line:` message.
- [ ] Run them and see them fail.
- [ ] Implement, and check that `tools/layout-tst` writes the same file as before (compare it with one written at 393160d).
- [ ] Commit: `build: a program can be written in Tryst`.

## Task 3: trystd's first modules, and `echo`

**Files:** create `tryst/trystd/sys.tst`, `env.tst`, `io.tst`, `bin/echo/main.tst`.

**Interfaces.** An address is a `Word`, as in `tryst/fsd/sys.tst`, since a raw pointer to a slice does not exist:

- `env::args(argc: Word, argv: Word) -> Args`; `Args.count`; `Args.at(i) -> Word`, the address of a string ended by a 0, asserting `i` in range.
- `io::length(s: Word) -> Word`; `io::byte(s: Word, i: Word) -> Tryte`.
- `io::Out`, made by `io::out(fd)`: a 243-tryte buffer with `put(Tryte)`, `str([Tryte])`, `cstr(Word)`, `num(Word)` and `flush() -> bool`. A full buffer is written out, a short write is continued, and `flush` gives `false` if any write so far failed.
- `io::read(fd, inout buf: [Tryte]) -> Result[Word, Word]`, the error being the negative code.

`Out` differs from the Rust `Line` on purpose: a `Line` drops what runs past 512 trytes, where `Out` writes it.

- [ ] Write the failing test: `echo` with a total length of 242, 243, 244 and 600 trytes, and with `é €`. Assert that `bin/echo/main.tst` is what `program_sources` gives, so the test cannot pass on the Rust.
- [ ] Implement, with `echo` exiting 1 when `flush` gives `false`.
- [ ] Run `tests/test_args.py`, `tests/test_env.py` and the new tests.
- [ ] Commit: `echo: in Tryst, over trystd's first modules`.

## Task 4: files and error texts, and `wc`

**Files:** create `tryst/trystd/fs.tst`, `tryst/trystd/error.tst`, `bin/wc/main.tst`.

- `fs::open(path: Word) -> Result[Word, Word]`, read only. It checks the length first and gives `E_NAMETOOLONG` past `PATH_MAX`, as the Rust `CPath` does. `fs::close(fd)`.
- `error::write(inout o: Out, code: Word)`: the texts of `Error::message` in `crates/trystd/src/io.rs`, `system error -27` for `E_AGAIN` included.
- `wc` follows `bin/wc/main.rs`: lines, words and code points, a name after each, a total for two or more files, and a message for each file it cannot read.

- [ ] Write the failing tests:
  - The two error tables agree: read both sources, compare every `E_` name and its text, and assert that at least 25 were found, so that a changed layout of either file cannot leave the test comparing nothing.
  - `wc` on an empty file, 243 trytes, 244 trytes, and text with no newline at the end.
  - `wc` on a directory, and on a path past `PATH_MAX`.
- [ ] Implement.
- [ ] Run `tests/test_args.py`, `tests/test_shell_pipes.py`, `tests/test_files_inline.py`, `tests/test_job_control.py` and the new tests. Job control matters here: it interrupts `wc` during a read, which the experiment did not cover.
- [ ] Commit: `wc: in Tryst`.

## Task 5: `head` and `touch`

**Files:** create `bin/head/main.tst`, `bin/touch/main.tst`; modify `tryst/trystd/fs.tst`.

- `fs::create(path) -> Result[Word, Word]`: opens to read, making the file if missing, with `O_CREAT` and `MODE_OPEN`.
- `fs::touch_now(path) -> Result[Word, Word]`: `FS_UTIMES` with the four words `0, UTIME_NOW, 0, UTIME_NOW`.
- `head` follows `bin/head/main.rs`: `-n N` with at most nine digits, headings for two or more files with a blank line between them, and usage with exit 1 for anything else that starts with `-`.

- [ ] Write the failing tests: `head -n` with the Nth newline as the last tryte of a read and as the first of the next; `head -n 1234567890` gives usage; a missing file first among three leaves no blank line before the first heading; `touch` on an old file changes its time and keeps its content.
- [ ] Implement both.
- [ ] Run `tests/test_file_tools.py`, `tests/test_login.py`, `tests/test_permissions.py`, `tests/test_init.py` and the new tests.
- [ ] Commit each program on its own: `head: in Tryst`, `touch: in Tryst`.

## Task 6: CI, measurements and documents

- [ ] Add `tryst/trystd/**` and `tests/*.tst` to the program cache's key in both jobs of `.github/workflows/ci.yml`. Without it, CI's saved cache would not be refreshed when the library changes.
- [ ] Measure each program's size and pages against its Rust, and `make benchmark` before and after. Put the figures in the PR with the date and the pin. Report anything larger or slower with its cause.
- [ ] `AGENTS.md`: "Every program of `bin/` is Rust" is no longer true. Say how a Tryst program is built, what it calls, and that `main.tst` wins.
- [ ] `docs/roadmap.md`: milestone 4 names the four programs. `README.md`: correct any claim that programs are all Rust.
- [ ] `CONTEXT.md`: an entry with the three decisions above as settled, and why the entry is `run` and an address is a `Word`.
- [ ] Run the whole suite, `make tryst-test`, `uv run ruff check tests tools` and `uv run ruff format --check tests tools`, each on its own.
- [ ] Review the whole diff with a reviewer new to the work, and run the over-engineering review. Fixes get a review of their own.
- [ ] Commit: `docs: programs in Tryst`.

## Done when

- The four programs on a fresh `disk.img` are the Tryst ones, and the whole suite passes with no expected output changed.
- The size and benchmark figures are in the PR.
- The tryst session knows which files exist, so that part 2 builds on them.

## Afterwards, not here

The other tools with no heap, in two groups: `hello`, `fail`, `spin`, `upper`, `printenv`, `uname`, `chmod` and `nologin`, which need little more library; then `free`, `df`, `uptime`, `stat`, `stty`, `cp`, `mv`, `nulld`, `zerod` and `randomd`, which need number fields, times and devices. If part 2's `Show` is close by then, the second group should wait for it.
