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
- **The kernel's deepest chain of calls is 1,437 trytes** of the 2,187 set aside, 1,032 of them `sys_random`'s own frame, into which the pool's cryptography is inlined. The next deepest entry, `rk_sys_spawnas`, takes about 890. (COUNTED in `trykern.s`, leaving out the assembly's own frames.)
- **The Rust has one cycle:** `post`, `act_on`, `stop` and `post` again, 132 trytes a round. Two rounds are the most there are: the second `post` sends SIGCHLD, which never stops a process.
- **Tryst's `false` is -1**, and the translated Rust takes any word but 0 for true. So a `bool` that crosses as it is turns every no into a yes (MEASURED in the compiled code).

## The order

| PR | Moves | Lines of Rust | Why there |
|---|---|---:|---|
| 1 | the build, the stack check, `sched`, and as much of `word`, `kdata` and `proc` as it uses | 295 | the trial covers it |
| 2 | `harts`, `info`, `boot`, `devices`, with `console`, `mem` and `trytes` | 827 | few call them; the rest of the plumbing comes with its first user |
| 3 | `names`, `procinfo`, `jobs`, `wait` | 747 | they call `signal` and `ipc`, and are mostly called with a process alone |
| 4 | `desc`, `ipc` | 1,006 | each calls the other |
| 5 | `signal`, `thread` | 844 | each calls the other |
| 6 | `mm`, `cred` | 1,108 | `mm` hands `cred` four ids, any of which may be -1; together they need no crossing for it |
| 7 | `syscall`, and the Rust that is left over | 495 | when nothing it calls is Rust but `random` |

`word`, `kdata`, `proc`, `console`, `mem`, `trytes` and the crate's root (799 lines) stay in both languages until PR 7, since Rust modules use them until then: the "Lines of Rust" of PR 2 counts the last three as ported, not as removed. `random.rs` (198 lines) stays, with what it needs.

Merging PRs 5 and 6 would save four of the crossings below. It is not done: 1,952 lines in one PR, in the part where a fault is hardest to find, is what decision 4 of the design avoids.

## The boundary, while both exist

- **What may cross:** a record's address, and numbers from 0 to 2^31 - 1. The Rust holds an `i32` as its unsigned value and an `i64` in two registers, so a negative number or a full word arrives wrong.
- **On the Rust side every such parameter and result is a pointer or an `i32`**, never `Word`: an `i64` parameter reads a second register, which Tryst never sets.
- **A `bool` crosses as 0 or 1**, made by an `if` on the Tryst side. **An `Option<Proc>` crosses as an address, or 0.**
- **Rust to Tryst:** the Rust declares `k$name` in the module the function left, behind a small function of the old name and type, so its callers, and the table of system calls, do not change.
- **Tryst to Rust:** a `rk_name` in the module that has it, removed by the PR that moves it.

These need more than that:

| PR | What crosses | How |
|---|---|---|
| 1 | the time for `sleeps_until` | read again from the record, where its caller just stored it |
| 2 | `mm::grow_stack`'s leaf entry, below 0 for the stack | counted from the table's first entry |
| 2 | `random::event`'s source | an `i32`, by decision 3 of the design |
| 3 | `group_orphaned`'s argument, any word from the user, and its errors | takes the process, reads `a1` and writes `a0` itself |
| 3 | `drives_any`, `signal::halted`, `cred::may_signal` | 0 or 1 |
| 4 | `client_of`, an `Option<Proc>` | an address or 0 |
| 4 | `rk_desc_inherit`'s parent, -1 for init | not at all: init inherits nothing, so the Rust does not ask |
| 4 | `signal::should_answer` | 0 or 1 |
| 5 | `signal::inherit`'s parent, -1 for init | the parent's number and 1 |
| 5 | `signal::fault` | 0 or 1 |
| 5 | `mm::free_slot`, an `Option<Proc>` | an address or 0 |
| 5 | `thread::end`'s exit code, any word, from `rk_release` | a second entry that reads `how` and the code from the ending process's saved `a0` and `a1`; it stores neither before `end` has seen that the process is not ending already |
| 7 | `random::u32`, up to 2^32 - 1 | as it is: a positive number arrives whole. For good |

- A test reads both compiled files: every name one takes from the other is defined there. The assembler refuses a missing one already; the test names the file to look in.

## Who makes a value, and who accepts it

| Value | One place that decides |
|---|---|
| A process's number, from a register or user memory | `Proc.alive`, before `Proc.of` |
| A record's field and its size | `include/layout.s`, through the generated `layout.tst` |
| A global's address | `kernel/data.s`, through `tryst/kernel/kdata.tst` alone |
| A name's prefix, `k$` | `tools/kernel.py`, and the assembly that calls it |
| The stack the kernel may use | `KSTACK_ROOM`, read by `tools/stack.py` |
| Whether a crossing says yes | the Tryst wrapper, as 0 or 1; the Rust compares with 0 |

## Every PR

1. **Rules first.** Break each rule of the Rust module in turn, and each crossing's yes and no, in a scratch copy, and run the tests that use it. A rule nothing notices gets a test, or a line in the decision record saying why no caller can see it. These tests land before the port, passing against the Rust.
2. **Port**, one Tryst module for each Rust one, comments that explain *why* kept. The Rust module goes in the same PR, but for the plumbing named above. `tools/subset.py --update` then lowers the Rust baseline, or `test_rust_subset` fails.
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

**Files:** `tools/stack.py` (new, the walk moved out of `tools/server.py`), `tools/build.py` (new: `BuildError`, `run`, and the Tryst build that both tools share, since `server.py` imports from `kernel.py` today), `tools/server.py`, `tools/kernel.py`, `tests/test_stack_walk.py` (new).

The walk takes one or more compiled files, their entries, the bound for each cycle, and the room.

- **A jump table's branch.** `jalr zero, 0(reg)` followed by a label and `.word`s of the function's own labels is a jump inside the function. If any of those words is not its own label, the build fails. Any other jump through a register is refused, as now.
- **Several entries**, the deepest of which counts.
- **A cycle through several functions**, given as a set of names and how many times round. It counts all their frames, that many times. A cycle nobody bounded fails the build and is named.
- **`detrytus ll`'s output**, where a function is the label under a `# @name` header. The labels inside one end in `$L`, `$S` and a number, or `$ret`, and a rule by name misses some, and with them the signal cycle. A call through a register reaches every function the file's data names. Rust and Tryst are walked as one graph, since each calls the other.

- [ ] Write the tests, over small made-up sections: a table's jump accepted, one with a foreign label refused, an unbounded cycle refused, a bounded one counted, a chain that goes Tryst, Rust, Tryst counted whole. And over today's `trykern.s`: 268 functions, 1,437 trytes, one cycle.
- [ ] See them fail, then move and extend the walk.
- [ ] Every server's depth is what it was before the move.
- [ ] Commit: `build: the stack walk reads jump tables, cycles and the kernel's Rust`.

## Task 3: a Tryst section in the kernel

**Files:** `tools/kernel.py`, `include/kernel.s`, `kernel/rt.s`, `kernel/data.s`, `Makefile`, `.gitignore`, `tests/conftest.py`, `tryst/kernel/lib.tst` (new), `.github/workflows/ci.yml`.

- `tools/kernel.py` also writes `kernel/kernel-tryst.s` from `tryst/kernel/lib.tst`, a section under `k$`, then walks both files. The assembly's own frames are added as `tools/server.py` adds a server's. Over `KSTACK_ROOM` the build fails and names the chain.
- The signal cycle's bound is 2, for `post`, `act_on` and `stop`, matched by part of the symbol, since the crate's names carry a hash. PR 3 adds `jobs`' `stopped`, a function of its own by then.
- `include/kernel.s` includes it before `data.s`.
- **The Makefile** gives the new file a rule of its own, not a second output of `trykern.s`'s: macOS's make 3.81 runs such a rule twice under `-j`. It depends on `tryst/kernel`, `layout.tst`, `detrytus.rev` and the tools. The walk over both files is a third step, which also depends on the assembly it reads. `BOOT_SOURCES` names both files, since its wildcard misses them on a clean tree.
- `k$tryst_panic(message, length)` prints `trylobite: panic in the kernel: `, the message and a newline, then halts with 99, as the Rust's panic does.
- `FSD_CHECKS=1` builds this section with its debug asserts too, with the same check of the first line that builds `fsd` again when the setting changes. CI's `fsd-checks` job then also runs the kernel's own tests, and checks this section's first line as it does `fsd`'s; the PR says how much longer it takes.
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
- Tryst calls the Rust's `rk_wake_one`, which exists, and a new `rk_post(p: *mut u8, sig: i32)`, whose result it does not use.
- The walks in `stuck` and `sample_load` are `while` loops over addresses.
- `sample_load` keeps the Rust's rounding, up for a climb and down for a fall. Division in Tryst truncates as Rust's does. Task 4 records what the Rust gives for a set of loads and averages, the ends of their ranges among them, and the test keeps those numbers.
- `Time.plus` finds the wrap by the sum being smaller than what it started from: the word wraps in Tryst, so the Rust's comparison would never be true.
- [ ] Port, then steps 3 to 5 of "Every PR".
- [ ] Commit: `kernel: the scheduler is Tryst`.

## Task 6: finish

- [ ] Reviews, the decision record, the documents.
- [ ] Open the PR, "The scheduler in Tryst, and a Tryst section in the kernel", with the measurements. Stop for the owner's merge.

## Where PR 1 departed from this

- What the Rust calls is declared in one file, `tryst.rs`, not in each module.
- The walk over both files is part of the section's own Makefile rule, not a
  third step: that rule already depends on the Rust's file and the assembly.
- The entries are the compiled functions the assembly names, found in it, so
  no list of them can go stale.
- Tasks 3 and 5 are one commit: a section with nothing in it has no entry.
- No test compares the names the two files take from each other: the walk
  refuses a name neither file nor the assembly defines.
- `nready` is gone from both languages, since nothing read it.

## What could go wrong in PR 1

- **Two copies of `Proc`.** `ready` is in both languages. Task 4's tests run a wake from each side.
- **The benchmark gain shrinks.** Each `enqueue` from Rust is now a call where it was inlined. The trial kept both copies of it. Measured in Task 5.
- **`rk_post` hides a cycle:** `k$pick`, `rk_post`, a wake, `k$enqueue`. It does not return to `k$pick`, and the walk over both files would say if it did.

---

# PR 2: harts, info, boot and devices

Branch `feat/kernel-devices-tryst`. The steps are those of "Every PR".

- [ ] **Rules.** Break each rule of `harts.rs`, `info.rs`, `boot.rs`, `devices.rs` and of the parts of `mem.rs` and `console.rs` they use; test what nothing notices. Commit: `tests: the rules of harts, info, boot and devices`.
- [ ] **Port** the four, with `console`, `mem` and the copying of trytes under them. `Span.put` waits for `cred` (PR 6). Commit: `kernel: harts, info, boot and devices are Tryst`.
- [ ] Break the Tryst the same way. Run the suite, plain and with `FSD_CHECKS=1`. Measure.
- [ ] Reviews, the decision record, the documents. Open the PR and stop for the owner's merge.

What crosses, besides the entries: `rk_grow_stack(p, pages)`, the pages counted from the stack table's first entry, and `rk_random_event(source)`, an `i32`.

# PR 3: names, procinfo, jobs and wait

Branch `feat/kernel-wait-tryst`. The steps are those of "Every PR".

- [x] **Rules.** Break each rule of `names.rs`, `procinfo.rs`, `jobs.rs` and `wait.rs`; test what nothing notices. Commit: `tests: the rules of names, procinfo, jobs and wait`.
- [x] **Port** the four. Commit: `kernel: names, procinfo, jobs and wait are Tryst`.
- [x] Break the Tryst the same way. Run the suite, plain and with `FSD_CHECKS=1`. Measure.
- [x] Reviews, the decision record, the documents. Open the PR and stop for the owner's merge.

What crosses, besides the entries. The Tryst calls `rk_post` (which now gives what the signal did), `rk_unpark`, `rk_may_signal`, `rk_ipc_ended`, `rk_desc_ended` and `rk_loader_ended`. The Rust calls `bury`, `names_ended`, `drives_any`, `join_group`, `stopped` and `set_name`; `sleeps` and `alarmed` go, as both sides of them are Tryst. `lookup`, `sleep`, `wait` and `waitpid` say 1 when the caller blocks.

# PR 4: desc and ipc

Branch `feat/kernel-ipc-tryst`. The steps are those of "Every PR". The two go together, as each calls the other.

- [x] **Rules.** Break each rule of `ipc.rs`, `desc.rs` and of the parts of `proc.rs` they use; test what nothing notices. Commit: `tests: the rules of desc and ipc`.
- [x] **Port** the two. Commit: `kernel: desc and ipc are Tryst`.
- [x] Break the Tryst the same way. Run the suite, plain and with `FSD_CHECKS=1`. Measure.
- [x] Reviews, the decision record, the documents. Open the PR and stop for the owner's merge.

What crosses, besides the entries. The Tryst calls `rk_should_answer` (0 or 1) and `rk_interrupt_sleeper`. The Rust calls `ipc_ended` for a thread that ends, `desc_inherit` for a process with a parent (so no number for "none" crosses), `client_of` (an address or 0; the Rust checks the number's range first, as it may be any word), and `copy_mem`, of ranges it has checked. `recv`, `call`, `receive`, `read`, `write` and `iocall` say 1 when the caller blocks. `rk_ipc_ended` and `rk_desc_ended` go.

# PR 5: signal and thread

Branch `feat/kernel-signal-tryst`. The steps are those of "Every PR". The two go together, as each calls the other.

- [x] **Rules.** Break each rule of `signal.rs` and `thread.rs`; test what nothing notices. Commit: `tests: the rules of signal and thread`.
- [x] **Port** the two. Commit: `kernel: signal and thread are Tryst`.
- [x] Break the Tryst the same way. Run the suite, plain and with `FSD_CHECKS=1`. Measure.
- [x] Reviews, the decision record, the documents. Open the PR and stop for the owner's merge.

What crosses, besides the entries. The Tryst calls `rk_new_thread` (the record of a free slot in a process's space, or 0) and `rk_may_signal` (0 or 1), as it did. The Rust calls `bury_thread` and `ends` as it releases a process, `kill` for one whose image will not come, `sigfpe` for a division by zero, `post` as the machine goes down, `interrupt_sleeper`, and `inherit` for a new process. `rk_post`, `rk_should_answer` and `rk_interrupt_sleeper` go, and so do `ipc_ended` and what the Rust's `Proc` did for them.

---

# PR 6: mm and cred

Branch `feat/kernel-mm-tryst`. The steps are those of "Every PR".

- [x] **Rules.** Break each rule of `mm.rs` and `cred.rs`; test what nothing notices. Commit: `tests: the rules of mm and cred`.
- [x] **Port** the two. Commit: `kernel: mm and cred are Tryst`.
- [x] Break the Tryst the same way. Run the suite, plain and with `FSD_CHECKS=1`. Measure.
- [x] Reviews, the decision record, the documents. Open the PR and stop for the owner's merge.

`mm.rs` did three things, so it becomes three modules, where every other module kept its name: `pages` (which pages are free, and the images the build loaded), `space` (a process's page tables, stack, windows and heap) and `spawn` (starting programs). `release`, which ends a process, goes to `wait` beside `bury`.

What crosses, besides the entries. The Tryst calls `rk_down_begin` and `rk_down_step`, as init and any other process ends. The Rust calls `grow_stack`, for `puts`, and still `post`, `down_waits` and `interrupt_sleeper`. Everything the Tryst asked of `mm.rs` and `cred.rs` goes, and with it what they asked of the Tryst: fourteen entries.

# PR 7: syscall, down, and the Rust that is left

Branch `feat/kernel-syscall-tryst`. The steps are those of "Every PR".

- [x] **Rules.** Break each rule of `syscall.rs` and `down.rs`, and of the parts of `mem.rs` and `console.rs` only they use; test what nothing notices. Commit: `tests: the rules of syscall and down`.
- [x] **Port** the two. Commit: `kernel: syscall and down are Tryst`.
- [x] Break the Tryst the same way. Run the suite, plain and with `FSD_CHECKS=1`. Measure.
- [x] Reviews, the decision record, the documents. Open the PR and stop for the owner's merge.

`random.rs` stays, with vetted cryptography under it, and of `word.rs` what it uses. `console.rs`, `kdata.rs`, `mem.rs`, `proc.rs` and `tryst.rs` go: no Rust calls Tryst any more.

What crosses for good: `rk_random_event(source)` and `rk_random_u32()`, from 0 to 2^32 - 1. The `sys_*` entries go, since the Tryst's own `match` calls the modules, and with them `grow_stack`, `post`, `down_waits` and `interrupt_sleeper`.
