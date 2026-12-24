# The kernel in Tryst (Tryst stage 4, part 2)

**Goal:** every module of `kernel/rust/trykern` but the entropy pool is Tryst, `tryst/kernel`, with every system call, record and message as it was, no slower, and the Rust it replaces gone.

**Design:** detrytus `docs/superpowers/specs/2026-12-24-tryst-stage-4-design.md`, "Part 2". Its goals, non-goals and four decisions hold and are not repeated here.

**Needs:** detrytus e096a4c or later (`builtin::csrr`, jump tables, one-word structs). It is merged, and CI's download of it exists.

This plan gives the order of all seven PRs and the first in full. Each later PR gets its own task list, in this file, as its first commit: what a module needs is known best when the one before it is done.

## What is known, and how

At trylobite 8e63ed3, with detrytus e096a4c's compiler, 2026-12-24.

- **The two languages call each other by name**, both ways, a small number passed and returned (MEASURED: a scratch kernel in which `rk_syscall` calls a Tryst function, which calls a Rust one, on every system call; `test_boot`, `test_kernel` and `test_harts` pass, 114 tests). Rust names a Tryst function with `#[link_name = "k$..."]`.
- **The section is included before `kernel/data.s`.** After it, the code lands in the data section, and the first call faults (MEASURED, by getting it wrong).
- **The whole suite passes** with everything trylobite builds today built by that compiler (MEASURED). Nothing in it has a jump table except four programs' functions.
- **The scheduler's hot path in Tryst**, `rk_pick` and `rk_requeue`: 151,098,815 steps of `make benchmark` on one hart against 155,123,003 (MEASURED). The total moves by about 0.15% either way with where the timer's ticks land.
- **The system call `match`** reaches a routine in 15 instructions, the Rust's table in 24 (COUNTED).
- **The kernel's deepest chain of calls is 1,437 trytes** of the 2,187 set aside, 1,032 of them `sys_random`'s own frame, into which the pool's cryptography is inlined. The next deepest entry takes 615. (COUNTED in `trykern.s`, by a walk like `tools/server.py`'s. It leaves out the assembly's own frames.)

## The order

| PR | Moves | Lines of Rust | Why there |
|---|---|---:|---|
| 1 | the build, the stack check, `sched`, and as much of `word`, `kdata` and `proc` as it uses | 295 | the trial covers it |
| 2 | `harts`, `info`, `boot`, `devices`, with `console`, `mem` and `trytes` | 827 | few call them; the rest of the plumbing comes with its first user |
| 3 | `names`, `procinfo`, `cred`, `jobs`, `wait` | 935 | they call `signal` and `ipc`, and are called with a process alone |
| 4 | `desc`, `ipc` | 1,006 | each calls the other |
| 5 | `signal`, `thread` | 844 | each calls the other |
| 6 | `mm` | 920 | what calls it is Tryst by then |
| 7 | `syscall`, and the Rust that is left over | 495 | when nothing it calls is Rust but `random` |

`word`, `kdata`, `proc` and the crate's root (575 lines) stay in both languages until PR 7. `random.rs` (198 lines) stays, with what it needs.

## The boundary, while both exist

- **What may cross:** a record's address, and numbers from 0 to 2^31 - 1. The Rust holds an `i32` as its unsigned value and an `i64` in two registers, so a negative number or a full word arrives wrong.
- **What does not fit goes through the process's record**, or is counted from another start. Three are known: a time (PR 1), a hart's number, -4 to 4 (kept inside PR 2), and the leaf entry that `mem` hands `mm::grow_stack` (PR 2, counted from the table's first entry).
- **Rust to Tryst:** the Rust declares `k$name` in the module the function left, so its callers do not change.
- **Tryst to Rust:** a `rk_name` in the module that has it, removed by the PR that moves it.
- A test reads both compiled files: every name one takes from the other is defined there. The assembler refuses a missing one already; the test names the file to look in.

## Who makes a value, and who accepts it

| Value | One place that decides |
|---|---|
| A process's number, from a register or user memory | `Proc.alive`, before `Proc.of` |
| A record's field and its size | `include/layout.s`, through the generated `layout.tst` |
| A global's address | `kernel/data.s`, through `tryst/kernel/kdata.tst` alone |
| A name's prefix, `k$` | `tools/kernel.py`, and the assembly that calls it |
| The stack the kernel may use | `KSTACK_ROOM`, read by `tools/stack.py` |

## Every PR

1. **Rules first.** Break each rule of the Rust module in turn, in a scratch copy, and run the tests that use it. A rule nothing notices gets a test, or a line in the decision record saying why no caller can see it. These tests land before the port, passing against the Rust.
2. **Port**, one Tryst module for each Rust one, comments that explain *why* kept. The Rust module goes in the same PR.
3. **Unchecked arithmetic becomes a `debug_assert`** of the bound its comment states.
4. **The whole suite**, on one hart and three, and once more with the kernel built with `--checks`.
5. **Measure**, before and after: `make benchmark` on one hart, the steps of each system call the PR touches, `tools/room.py`, and the deepest stack. More than 1% on the benchmark or 10% on a call stops the PR for the owner's word.
6. **Review:** over-engineering, then a fresh reader of the whole diff, who writes a failing test for each fault found. Fixes are reviewed again.
7. **Record:** `docs/decisions/`, and every place in `docs/kernel.md`, `AGENTS.md`, `CONTEXT.md` and `README.md` that names the Rust file.

A bug found on the way gets an issue and its own PR. The port copies it, and says so.

---

# PR 1: the build, the stack check and the scheduler

Branch `feat/kernel-sched-tryst`.

## Task 1: the new compiler

- [ ] Move `detrytus.rev` to e096a4c089812cdc9cb5f0e839760618f4c94b58.
- [ ] Build everything and run the suite.
- [ ] Record what changes in the servers: `make benchmark`, and each section's size.
- [ ] Commit: `build: move the detrytus pin to e096a4c (one-word structs, jump tables)`.

## Task 2: the stack walk is its own tool, and reads a kernel

**Files:** `tools/stack.py` (new, the walk moved out of `tools/server.py`), `tools/server.py`, `tests/test_stack_walk.py` (new).

The walk takes one or more compiled files, their entries, the bound for each cycle, and the room.

- **A jump table's branch.** `jalr zero, 0(reg)` followed by a label and `.word`s of the function's own labels is a jump inside the function. If any of those words is not its own label, the build fails. Any other jump through a register is refused, as now.
- **Several entries**, the deepest of which counts.
- **A cycle through several functions**, given as a set of names and how many times round. It counts all their frames, that many times. A cycle nobody bounded fails the build and is named.
- **`detrytus ll`'s output**, where a function is a label without `$L`, and a call through a register reaches every function the file's data names. Rust and Tryst are walked as one graph, since each calls the other.

- [ ] Write the tests, over small made-up sections: a table's jump accepted, one with a foreign label refused, an unbounded cycle refused, a bounded one counted, a chain that goes Tryst, Rust, Tryst counted whole.
- [ ] See them fail, then move and extend the walk.
- [ ] Every server's depth is what it was before the move.
- [ ] Commit: `build: the stack walk reads jump tables, cycles and the kernel's Rust`.

## Task 3: a Tryst section in the kernel

**Files:** `tools/kernel.py`, `include/kernel.s`, `kernel/rt.s`, `kernel/data.s`, `Makefile`, `.gitignore`, `tests/conftest.py`, `tryst/kernel/lib.tst` (new), `.github/workflows/ci.yml`.

- `tools/kernel.py` also writes `kernel/kernel-tryst.s` from `tryst/kernel/lib.tst`, a section under `k$`, then walks both files. The assembly's own frames are added as `tools/server.py` adds a server's. Over `KSTACK_ROOM` the build fails and names the chain.
- `include/kernel.s` includes it before `data.s`.
- `k$tryst_panic(message, length)` prints `trylobite: panic in the kernel: `, the message and a newline, then halts with 99, as the Rust's panic does.
- `FSD_CHECKS=1` builds this section with its debug asserts too, and its first line says so. CI's `fsd-checks` job then also runs the kernel's own tests; the PR says how much longer it takes.
- [ ] Tests: a section that panics halts with 99 and its message; a chain too deep fails the build; `FSD_CHECKS` reaches the section.
- [ ] Commit: `kernel: a Tryst section beside the Rust`.

## Task 4: the scheduler's rules

Break these in the Rust, one at a time, and see which tests notice.

| State | Values |
|---|---|
| Run queue | empty, one, wrapped past its last slot, holding one that stopped or ended since it joined |
| A record's marks | queued or not, listed or not, both, neither |
| What it waits for | sleep, an alarm by notice, an alarm by signal, sleep and an alarm |
| The time | long past, exactly now, the next tick, across the low word's wrap |
| Load averages | all 0, climbing, falling, one period due, many due |
| Nobody ready | all ended, a sleeper, an armed device with and without somebody waiting, a deadlock |

- [ ] Add a test for each rule nothing notices, passing against the Rust.
- [ ] Commit: `test: the scheduler's rules`.

## Task 5: the scheduler

**Files:** `tryst/kernel/{word,kdata,proc,sched}.tst` (new), `kernel/sched.s`, `kernel/rust/trykern/src/{proc,procinfo,mm,signal,lib}.rs`; `sched.rs` removed.

- `Proc` is `#[derive(Copy, Clone)] struct Proc { at: Word }`, with the methods the scheduler uses and no others.
- The assembly calls `k$pick`, `k$requeue` and `k$stuck`.
- The Rust calls `k$enqueue` and `k$unlist`, each with a record.
- **A time does not cross.** `sleeps_until(p, time)` becomes two functions that read the time where its caller just stored it: `k$sleeps(p)` from the saved `a1` and `a2`, `k$alarmed(p)` from `PCB_ALARM` and `PCB_ALARMH`.
- Tryst calls the Rust's `rk_wake_one`, which exists, and a new `rk_post(p, signal)`, whose result it does not use.
- The walks in `stuck` and `sample_load` are `while` loops over addresses.
- `sample_load` keeps the Rust's rounding, up for a climb and down for a fall. Division in Tryst truncates as Rust's does; a test compares the two over every load from 0 to 243 and averages at the ends of their range.
- [ ] Port, then steps 3 to 5 of "Every PR".
- [ ] Commit: `kernel: the scheduler is Tryst`.

## Task 6: finish

- [ ] Reviews, the decision record, the documents.
- [ ] Open the PR, "The scheduler in Tryst, and a Tryst section in the kernel", with the measurements. Stop for the owner's merge.

## What could go wrong in PR 1

- **Two copies of `Proc`.** `ready` is in both languages, and each keeps `nready`. Task 4's tests run a wake from each side.
- **The benchmark gain shrinks.** Each `enqueue` from Rust is now a call where it was inlined. The trial kept both copies of it. Measured in Task 5.
- **`rk_post` hides a cycle:** `k$pick`, `rk_post`, a wake, `k$enqueue`. It does not return to `k$pick`, and the walk over both files would say if it did.
