# The programs onto trynum (#223, migration step 4)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** every program in `bin/`, `sbin/` and `tests/*.rs` uses trynum's types and `say!`. trystd's old forms go: the `print!` family, `write_fmt`, the `Display` impls, `Line::num` and `num_right`, every binary-integer form beside a `_w` twin, and the i32 system-call forms. The twins are renamed back to std's names. Ids are read whole. The programs' baseline entries fall to zero, except the recorded exceptions.

**Issue:** #223 (sub-issue of #210). It finishes #221's ruling 4 and #241's check 2 ("trystd makes system calls through it, with whole-word arguments and results").

**Precedent:** #221's plan (`2026-12-08-trystd-migration.md`) and #241's plan (`2026-12-09-trysys.md`). Their decisions hold here:
- strategy (A): a twin has its own body, so no program grows until it moves;
- twins are `_w`, and #223 deletes the old form and renames the twin back;
- `Word` for values, `usize` for indices, `DWord` for the clock and for values past a word, `B32`/`B64` where binary by nature;
- `Debug` only in host tests (ruling 10);
- the 1% benchmark line applies to each PR against its own base on main.

## Decisions for the owner

1. **The float programs.** 14 of the 19 floats are in `bin/rmandel`, not `rsqrt` (the issue says all are in `rsqrt`).
   - `rsqrt` (5 floats, the only user of core's float formatting):
     - (a) **Retire it.** Pro: drops core's 23 float-formatting items, its test and its line in docs/kernel.md; it exists to show float formatting, which the subset forbids. Con: one toy fewer.
     - (b) Ternary fixed point. Pro: keeps the toy. Con: its output changes anyway, since `{}` of an f64 cannot be kept, so it is a new program with a new test.
     - **Recommend (a).**
   - `rmandel` (14 floats, a README demo):
     - (a) **Ternary fixed point in a `Word`** (scale 3^k). Pro: keeps the demo. Con: an edge cell of the picture may change; then the test's expected picture changes too, named in the PR.
     - (b) Retire it. Pro: least work. Con: loses the README's demo.
     - **Recommend (a).**
2. **When the old forms go.**
   - (a) **As they lose their last caller.** Each PR deletes every old form, `Display` impl and print-family path it left with no caller, and those forms' pins in `tests/redges.rs`. The full suite builds every program, so the compiler proves no caller is left. PR 8 deletes the rest, the i32 system-call forms with them. It then renames every twin back in one sweep. The `_w` suffix makes that sweep a mechanical rename the compiler checks.
   - (b) All of it in PR 8. Pro: the group PRs stay smaller. Con: nothing checks that a group really left the old forms. A straggler found in PR 8 then grows there, outside its group's measurement.
   - **Recommend (a).**
3. **Widening ids together with their readers.**
   - (a) **A PR of its own (PR 3).** It moves every caller of `users::` and of the id readers. It reads `Cred`, `Passwd`, `Group` and `Metadata`'s ids whole, through `Words::word_w`. It lifts the 0..=i32::MAX refusal in `setresuid_w`, `setresgid_w`, `chown_w` and `setgroups_w`. It deletes `users`' old forms. Pro: this is the change where a mistake reads as root, so it gets its own review. Con: one PR more.
   - (b) In PR 8 with the other deletions. Pro: fewer PRs. Con: buries a security-relevant change in a large mechanical diff.
   - **Recommend (a).**
4. **#206 (a lone `[` taken for a glob).**
   - (a) **Its own small PR, any time before PR 5 (sh).** Pro: a behaviour change with its own tests stays out of a migration whose rule is "no output changes". Con: none found; it touches only `is_pattern` in `bin/sh/glob.rs`.
   - (b) Inside PR 5. Pro: `glob.rs` is touched once. Con: mixes a fix into a migration.
   - **Recommend (a).**
5. **What `run` returns.** 77 programs have `fn run() -> i32`. That `i32` is counted, and it is in every program.
   - (a) **`Word`:** `impl Termination for Word`. `_finish` exits through `process::exit_w`, so the code reaches the kernel whole and is never cut. Measured naively, through `to_i32`, it cost `substgrab` 56 trytes. PR 1 measures the exit path and takes the smaller of the two.
   - (b) Keep `i32` and exempt `run`'s return type as an ABI position. Pro: no change in 77 files. Con: a binary integer stays in every program, and the exemption is new.
   - (c) std's `ExitCode`, holding a `Word`. Pro: std's name. Con: a type more for what a `Word` says.
   - **Recommend (a).** trystd's unused `ExitCode(i32)` goes in PR 8.
   - In the same PR, `Termination for Result<T, E>` takes `E: io::Piece` instead of `E: Display`. `process::Message` gets a `Piece` impl. So `main!` stops printing through core::fmt.
6. **`Arc` in programs.** Ruling 7 records `Arc` as an exception in `trystd` and `tryssh` only. Programs whose threads share a value use it too: `ssh` (4), `sshd` (6), `telnet` (5), `telnetd` (4), `httpd` (2), `rthreads` (2), and the tests `rclone` (2) and `rstd` (3).
   - (a) **Extend the exception to those programs, for the same reason.** Pro: no hand-written reference counting, no more `unsafe`. Con: 28 baseline entries stay.
   - (b) Replace each. Con: more `unsafe`, which the subset's anti-goal forbids.
   - **Recommend (a).**
7. **`sh`'s `Rc`** (8 uses). A function's body is an `Rc<Command>`, so that a running body outlives a redefinition of its function.
   - (a) **Store `Box<Command>`, and clone the body when the function is called.** Pro: the least code, with the same behaviour. Con: each call copies the tree; PR 5 measures a script that calls a function in a loop.
   - (b) An arena: bodies in a `Vec`, functions name an index, nothing freed until exit. Pro: no copy. Con: a redefinition keeps the old body for ever, and it is more code.
   - (c) Record `Rc` as an exception. Con: `Rc` is single-threaded, so ruling 7's reason does not cover it.
   - **Recommend (a).**
8. **A guest test program's output.** Some guest programs print with `{:?}` (`renv`'s strings and lists, `rsig`'s `Option`s). Copying Debug's quoting by hand is code with no purpose.
   - (a) **A guest test program may change what it prints, together with its Python test, where the old text came from `Debug`.** `bin/` and `sbin/` output never changes, except the changes this plan names: `rfact` and the float programs. Pro: the tests keep checking the same facts. Con: a test's expected text changes in the same PR.
   - (b) Reproduce every byte. Con: hand-written Debug formatting in test code.
   - **Recommend (a).** As in #221's 2b, where `rstd` changed with `tests/test_trystd.py`.
9. **A guest test program crossing a page.** `tests/substgrab` has 6 trytes spare, and any change to it crosses.
   - (a) **For `tests/*.rs`, report a crossing in the PR and go on.** They are not shipped, and the test machine has 243 pages. A crossing in `bin/` or `sbin/` still stops the work.
   - (b) Stop on every crossing. Con: PR 7 stops on `substgrab` whatever is done.
   - **Recommend (a).**
10. **#237 (shrink `Word::write_decimal`).** #221's reviews made it a prerequisite. The scratch measurements (Baseline, below) show that `emit(Word)` is already 64 trytes smaller than `Line::num` in `ssh`. In `wc`, the growth came from `Word` counters, not from printing.
    - (a) **#237 lands before PR 4 (the small tools), not before PR 1.** Pro: PRs 1 to 3 need not wait. Con: none found.
    - (b) Before everything, as agreed in #221.
    - **Recommend (a).**

Settled elsewhere, recorded here:
- `bin/rfact` moves to `DWord` and prints up to 25! instead of 34! (the spec). Its usage message says 25, and `tests/test_rust.py` changes with it. The column stays 39 wide, so lines 1! to 20! are unchanged.
- tryssh's 42 binary ints change in place, with `ssh`, `sshd` and `ssh-keygen` (owner, 2026-12-09).
- trystd gets its own `Duration`, with `Word` and `DWord` inside and std's shape (#221, answer 3).

## Global constraints

- **Behaviour.** Program output stays byte-for-byte the same, except the changes named in the decisions. The ABI, the message layouts and the disk format don't change. Ids past an i32 become possible (PR 3), named in that PR as an intended change.
- **The baseline only falls,** except where the owner agrees to a raise, named in the PR.
- **Ternary first.** Never trade a ternary path for a binary one for size or speed.
- **Two hazards from #221's review:**
  - `sayln!` cuts a line at 511 bytes and drops the newline. Write anything that can be longer with `write_all`, not `Line`. Sites found: `rsort` (`writeln!(out, "{line}")`), `date` (`println!` of the rendered format), `ntpctl` (`print!("{out}")`), `tcpthreads` (`print!("{t}")`), `renv` (`vars {:?}`, every variable), and httpd's log lines and headers. httpd builds Strings, so it writes numbers into them with `Word::write_decimal` and a closure.
  - A `u8` is one raw octet: `u8` is not a `Piece`. A `u8` that holds a number (an octet of an address, an hour) widens to `usize` or `Word` before `emit`.
- **Repository rules.** No em dashes in prose. Commits use Conventional Commits naming #223 and end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Never force-push; merge main into the branch when it moves. Each PR starts from main after the previous one merges.

## Measuring (every PR)

A program's size depends on the checkout's absolute path (#248). Cargo hashes a path dependency's absolute path into its metadata, which changes the mangled names and so the layout. The same commit built at two paths differed by about 40 trytes (httpd: 62,300 and 62,340). A rebuild at the same path is identical. The cache's key ignores the path, so one worktree can read a program another path built.

Until #248 is fixed:
- Measure the base and every PR from **one fixed checkout path**, and record that path with the table. Never compare numbers from different paths.
- Build **clean**: an empty `TRYLOBITE_CACHE`, and a fresh Rust work directory for each program.
- Treat a program within about 60 trytes of its next page as at risk, whatever the measurement says.
- When the fix lands, sizes may move by tens of trytes. Measure the base again then, before the next PR's comparison.

- Measure at the PR's base on main, then at its head, from the same checkout path, with the scripts in the Appendix.
- Sizes: every program of `bin/`, `sbin/` and `tests/*.rs`, as trytes, the page its image ends in, and the trytes to spare before the next page.
- Benchmark: `TRYLOBITE_CACHE=<that run's cache> make benchmark`. Check that the cache gained no entry. A new entry means make built a program in a reused work directory, so the run does not count.
- Report in the PR: the benchmark before and after, and every program whose size changed, with its spare room.

## Stop conditions (every PR)

Stop and go back to the owner when:
- a program of `bin/` or `sbin/` ends in a later page than at the PR's base (decision 9 for `tests/*.rs`);
- `make benchmark` is more than 1% over the PR's base;
- a subset count rises, other than a raise the owner has agreed;
- output changes in a way this plan does not name.

## Baseline (c46fdaa, 2026-12-10)

- `make benchmark`: **191,528,948 steps**, from a cache of clean builds.
- Every program built clean twice at one checkout path, with identical sizes both times. The full table, with its path, stays outside the repository with the measurement notes. Each PR measures its own base again.
- Subset counts today (`tools/rust-subset-baseline.txt`):
  - `bin/`: `int-binary` 506, `fmt-macro` 51, `alloc-other` 19, `float` 19, `derive-debug` 3, `core-fmt` 2, `unsafe-no-safety` 1.
  - `sbin/`: `int-binary` 191, `fmt-macro` 57, `alloc-other` 15, `core-fmt` 2, `unsafe-no-safety` 2.
  - `tests/`: `fmt-macro` 105, `int-binary` 127, `alloc-other` 5.
  - The libraries' recorded exceptions that #223 removes: `trystd` `int-binary` 487 (including the hand raise of `sys.rs` from 77 to 82), `core-fmt` 37, `fmt-macro` 10; `tryhttp` `int-binary` 35, `core-fmt` 4, `fmt-macro` 8; `trysvc` `int-binary` 1; `tryssh` `int-binary` 42. `Arc` (`alloc-other`) stays.

The tightest programs (trytes to spare before the next page):

| Program | Trytes | Spare | Its PR |
|---|---:|---:|---|
| tests/substgrab | 9,837 | 6 | 7 |
| bin/ssh | 147,472 | 152 | 2 |
| sbin/ntpd | 29,232 | 294 | 6 |
| bin/su | 29,104 | 422 | 3 |
| bin/ssh-keygen | 68,346 | 546 | 2 |
| bin/grep | 9,294 | 549 | 4 |
| bin/head | 9,138 | 705 | 4 |
| bin/rmandel | 9,014 | 829 | 4 |
| bin/wc | 8,870 | 973 | 4 |
| tests/rheap | 8,743 | 1,100 | 7 |
| bin/mv | 8,473 | 1,370 | 4 |
| tests/dirgrab | 8,320 | 1,523 | 7 |
| sbin/ifconfig | 8,238 | 1,605 | 6 |
| tests/svcwho | 8,222 | 1,621 | 3 |
| tests/modegrab | 7,912 | 1,931 | 7 |

`passwd` has 2,805 spare since #221's 2c, and `sshd` 6,579. Every other program has more than 2,000.

**Scratch measurements** (c46fdaa, clean builds, not committed). They were built in a scratch worktree at another path than the base, so each figure may be off by about 40 trytes (#248). They give the size estimates below:

| Change | Effect |
|---|---:|
| `wc` whole: three `u32` counters to `Word`, `Line::num` to `emit`, `esayln!` | +424 trytes (973 spare to 549); benchmark +0.22% |
| `ssh`: its one `Line::num(port)` to `emit(Word)` | −64 |
| `su`: `getuid`/`geteuid` against `ROOT` to the `_w` twins against `ROOT_W` | −16 |
| `substgrab`: `run() -> Word`, through `to_i32` | +56 (crosses its page) |
| #221 2a's option (B): every `sys` old form through its word twin | mean +509, at most +1,512 |
| #241 stage 2: system calls through trysys | +40 to +64 per program |

So printing a `Word` costs less than `Line::num`. A `Word` carried through arithmetic in a loop costs about 150 trytes per value. Dropping core::fmt saves thousands (AGENTS.md: about 6,000).

## Size estimates by PR

Rough, from the measurements above.

| PR | Expected | At risk |
|---|---|---|
| 1 | Programs that return a `Result` shrink, since `main!` stops using core::fmt. No other program changes. | none |
| 2 | `ssh` +100 to +300: the exit code (+56), the window count as a `Word` in tryssh's channel, and the port (−64). `B32` costs nothing (`repr(transparent)`). `ssh-keygen` +50 to +250. | **`ssh` (152) is likely to cross.** `ssh-keygen` (546). |
| 3 | `su` +100 to +400: the exit code, and `Cred` and `Passwd` with `Word` fields. The other id programs have room. | **`su` (422).** |
| 4 | `wc` +424 (measured). `head`'s counts as `Word`, +200 to +400. `grep` about +60. `rmandel` and `rfact` likely shrink: soft floats, `u128` and core::fmt go. Benchmark: `wc` alone is +0.22%. | **`head` (705)**, `grep` (549), `wc` (549 after). |
| 5 | `sh` has 13,151 spare, so no page risk. The benchmark runs through `sh`. | the benchmark |
| 6 | `ntpd` sheds core::fmt only if all of it goes in this PR (`format!`, `println!`, `Message`'s `Display`, `Duration`): thousands saved. | `ntpd` (294) if its core::fmt is split across PRs |
| 7 | Test programs shed core::fmt. | `substgrab` (6) crosses (decision 9) |
| 8 | Renames and deletions: no size change expected. | none |

## The pull requests

Eight PRs, in order. Each starts from main after the previous one merges, because they all touch the baseline, `tests/redges.rs` and trystd's old forms. The order puts the tightest programs first: SSH (152 spare), then ids (`su`, 422). If they cannot fit, the owner decides early.

Every PR runs the full gate (below), measures as above, and lowers the baseline with `uv run python tools/subset.py --update`. Every PR also deletes the old forms it left with no caller (decision 2), with their pins in `tests/redges.rs`.

Done for every PR:
- its programs' entries in `tools/rust-subset-baseline.txt` are gone, except the recorded exceptions;
- the programs call no old form;
- the output is unchanged, except what the PR names;
- no stop condition is hit.

### PR 1: what the programs need from the libraries

Nothing moves yet. This PR adds what the later PRs need.

**Files:**
- `crates/trynum/src/word.rs`, `dword.rs`: `AddAssign` and `SubAssign`, since counters use `+=`; `DWord::write_decimal`, with host tests in `crates/trynum/tests/spellings.rs` at the edges (0, ±1, ±`Word::MAX` ± 1, `DWord::MAX`, 25!).
- `crates/trystd/src/io.rs`: `impl Piece for DWord`; `Piece` for `process::Message`.
- `crates/trystd/src/process.rs`: `Termination for Word` (decision 5); the `Result` impl's bound becomes `E: Piece`.
- `crates/trystd/src/lib.rs`: `_finish` takes a `Word`.
- `tests/rsay.rs` with `tests/test_say.py`: `DWord` pieces, checked against Python.
- A guest test that a `Word` exit code past an i32 reaches the parent whole, through `wait`. It should fail with the `to_i32` exit path.

- [ ] **Step 1:** Write the tests. See each fail for the intended reason.
- [ ] **Step 2:** Implement. Measure the two exit paths (`to_i32`, `exit_w`) on `substgrab`, `echo` and `grep`, and keep the smaller.
- [ ] **Step 3:** Run the gate and measure.
- [ ] **Step 4:** Commit: `feat(trystd): what the programs need to move onto trynum (#223)`.

### PR 2: SSH

**Files:**
- `crates/tryssh/src/*.rs`: 33 `u32` to `B32` (the wire API: `Writer::u32`, `Reader::u32`, the message constants, `Link`, `parse_data`, `disconnect`); `Window::space` and its arithmetic in `channel.rs` to `Word`; the cipher's nonces and seek in `transport.rs` to `B64`.
- `bin/ssh/main.rs`, `sbin/sshd/main.rs`, `bin/ssh-keygen/main.rs`: whole.
- `docs/rust-subset.md`: the `Arc` exception extended (decision 6).

- [ ] **Step 1:** Check that the suite's ssh tests (`tests/test_ssh*.py`) cover the window's arithmetic. If not, add a test that sends more than one window's worth through a channel, and see it pass at the base.
- [ ] **Step 2:** Change tryssh and the three programs together.
- [ ] **Step 3:** Measure `ssh` first. If it crosses, stop for the owner. The options are #237 first, a smaller form of the window arithmetic, or accepting the page.
- [ ] **Step 4:** Run the gate. Commit: `refactor(tryssh): SSH integers as B32, B64 and Word, with ssh, sshd and ssh-keygen (#223)`.

### PR 3: ids, whole

**Files:**
- `crates/trystd/src/users.rs`: `Cred`, `Passwd` and `Group` hold `Word`s, read with `Words::word_w`; `check_id`'s refusal goes; the old forms go.
- `crates/trystd/src/fs.rs`: `Metadata`'s `uid`, `gid` read whole; `chown_w` without the refusal.
- The programs, whole: `bin/chown`, `id`, `login`, `ls`, `passwd`, `ps`, `stat`, `su`, `tar`, `whoami`; `sbin/svcd`, `svctl`; `tests/asuser.rs`, `dropwrite.rs`, `svckill.rs`, `svcparent.rs`, `svcwho.rs`.
- `tests/redges.rs`, `tests/test_trystd_edges.py`: the pins below.

- [ ] **Step 1: Write the failing tests.**
  - As root, `setresuid_w` to 2^32, then `getuid_w` reads 2^32. Lift the refusal before widening the readers, and see the test read 0, root's id. That is the bug the order of this PR prevents.
  - The same for a gid, a supplementary group, and a file's owner through `chown_w` and `metadata`.
  - `register_w`'s version and `reply_w`'s value past an i32 read back whole (#223's comment).
- [ ] **Step 2:** Widen the readers, then lift the refusals.
- [ ] **Step 3:** Move the programs. `su`, `passwd`, `login` and `sshd` compare with `ROOT_W`.
- [ ] **Step 4:** Measure `su` first. Run the gate. Commit: `feat(trystd): ids read and set whole, with their programs (#223)`. The body names ids past an i32 as an intended change.

### PR 4: bin/, the tools and toys

Every program of `bin/` that PRs 2 and 3 did not move, except `sh`. Tasks run tightest first, so a crossing shows early: `grep`, `head`, `wc`, `mv`, `touch`, `printenv`, `chmod`; then the benchmark's `rsort` and `tee`; then the toys `rfact`, `rmandel`, `rsqrt` (decision 1) and `rthreads`; then the rest: `cp`, `date`, `df`, `diff`, `dmesg`, `echo`, `fail`, `fetch`, `find`, `free`, `hello`, `host`, `kill`, `less`, `nc`, `ping`, `sleep`, `sort`, `spin`, `stty`, `telnet`, `top`, `uname`, `upper`, `uptime`, `vi`, `xargs`.

Depends on #237 (decision 10).

- [ ] **Step 1:** Port each program: values to `Word` or `DWord`, `Line::num` and the print family to `say!`, `run` to `Word`. Mind the 511-byte sites (`rsort`, `date`). Commit per cluster, measuring as each lands.
- [ ] **Step 2:** `rfact` to `DWord`, up to 25!, with `tests/test_rust.py`. `rmandel` to fixed point, with the test's picture if a cell changes. `rsqrt` as decided, with docs/kernel.md and the README's table.
- [ ] **Step 3:** Run the gate. Commit per cluster, for example `refactor(bin): small tools onto trynum and say! (#223)`.

### PR 5: sh

After #206 (decision 4).

**Files:** `bin/sh/*.rs`: 167 `int-binary` (indices stay `usize`, values become `Word`); `Rc` per decision 7; the three `derive(Debug)` in `lex.rs` to `cfg_attr(test)`; a `SAFETY` line for `EDITOR` in `main.rs`.

- [ ] **Step 1:** Add a test that calls a shell function in a loop and redefines it while it runs. See it pass at the base.
- [ ] **Step 2:** Port module by module: `lex`, `parse`, `expand`, `glob`, `arith`, `vars`, `run`, `builtin`, `edit`, `out`, `main`. Run `tests/test_shell*.py` after each.
- [ ] **Step 3:** Measure the benchmark, and the function test's steps.
- [ ] **Step 4:** Run the gate. Commit: `refactor(sh): onto trynum and say! (#223)`.

### PR 6: sbin/ and trystd's Duration

**Files:**
- `crates/trystd/src/time.rs`: trystd's own `Duration`, in place of core's, with `Word` and `DWord` inside and std's method names. Its callers in `net.rs`, `thread.rs`, `signal.rs` and `io/form.rs` change with it, as do the `Duration` lines of `bin/sleep`, `tests/rrandom.rs`, `rsay.rs`, `rstd.rs` and `tcptimeout.rs`.
- `crates/tryhttp`: its old forms (`http_date`, `clf_date`, `parse_http_date`, `Config::timeout`, ...) go once httpd uses the twins.
- The programs, whole: `sbin/ntpd`, `ntpctl`, `httpd`, `fsck`, `dhcp`, `telnetd`, `ifconfig`, `nologin`. `httpd`'s `VecDeque`s become a `Vec` used as a queue. `fsck` gets its two `SAFETY` lines.

`ntpd` sheds core::fmt only if all of it goes in this PR. Do not split it.

- [ ] **Step 1:** Pin `Duration`'s edges (std's `new` carrying nanoseconds into seconds, `from_micros`, `as_secs`, `subsec_nanos`) in trystd's host tests, at the base, before changing it.
- [ ] **Step 2:** Implement. Run `cargo test` in `crates/tryhttp` and `crates/trystd`.
- [ ] **Step 3:** Measure `ntpd` first. Run the gate. Commit per program group.

### PR 7: the guest test programs

Every `tests/*.rs` not yet moved. The largest is `rstd.rs` (55 `fmt-macro`). Decision 8 lets `renv` and `rsig` change their Debug text together with their tests. `renv` writes its variables with `write_all`, since they can pass 511 bytes. Direct calls to `sys::call` and `sys::ticks` (`renv`, `rtime`, `rpipe`) move to `call_w` and `ticks_w`.

- [ ] **Step 1:** Port, running each test's Python file as it lands.
- [ ] **Step 2:** Run the gate and measure. Commit: `test: the guest programs onto trynum and say! (#223)`.

### PR 8: the old forms go, the twins take std's names

**Files:** across trystd, tryhttp and trysvc, every program, `lib/rust-start.s`, `tools/rust-subset-baseline.txt`, `docs/rust-subset.md`, `AGENTS.md`, `CONTEXT.md`.

- [ ] **Step 1:** Delete what is left: the `print!`, `println!`, `eprint!` and `eprintln!` macros, `_print`, `_eprint`, `Write::write_fmt`, the `Display` impls listed in docs/rust-subset.md, `Line::num` and `num_right`, `Termination for i32`, `ExitCode`, and every old form beside a twin. Then delete trystd's `call`, `callu`, `more` and `word_at`, and the start code's `sys`, `sysu`, `sys_more` and `word_at`, which nothing calls any more.
- [ ] **Step 2:** Rename every twin back (`getuid_w` to `getuid`), across the tree. The compiler checks the rename.
- [ ] **Step 3:** The baseline: `sys.rs`'s hand raise goes, the `core-fmt` and `fmt-macro` exceptions go, and `trystd`'s `core-fmt` and `fmt-macro` reach zero. docs/rust-subset.md: the Today column, the recorded exceptions (`Arc` only), the printing section without the old family. AGENTS.md: the `println!` mention in trystd's list, and "#223 removes" becomes past. CONTEXT.md: an entry with the decisions and the numbers.
- [ ] **Step 4:** Check the issue's list:
  - `git grep` finds no `print!`, `println!`, `eprint!`, `eprintln!`, `write!` or `writeln!` in `bin/`, `sbin/`, `tests/` or the crates (build scripts excepted);
  - trystd makes every system call through trysys, so #241's check 2 holds.
- [ ] **Step 5:** Run the gate and measure. Commit: `refactor(trystd): the old forms go; the word forms take std's names (#223)`.

## Review focus

1. **Output is unchanged.** Every changed line of output is named by a decision, with its test.
2. **Ids.** A uid of 2^32 is never root. The PR 3 test was seen failing for that reason.
3. **Pages.** A table of every program whose size changed, from clean builds, against the PR's base.
4. **The 511-byte and `u8` hazards.** Each site listed above writes the same bytes.
5. **No old form is left behind.** A PR's programs call none; PR 8's deletion is the proof.

## The full gate

```sh
set -e -o pipefail
uv run pytest -n auto --dist worksteal
uv run python tools/subset.py
uv run ruff check tests tools
uv run ruff format --check tests tools
(cd crates/trynum && cargo test)
(cd crates/trystd && cargo test)
(cd crates/tryhttp && cargo test)
```

Delete any untracked `Cargo.lock` cargo leaves; never touch a tracked one.

## Appendix: the clean-build measurement

`clean_one.py`, kept outside the checkout and run from the checkout's root with a source path:

```python
import sys
from pathlib import Path
sys.path.insert(0, "tools")
import fs
src = Path(sys.argv[1])
n = fs.join_word(fs.built(src)[3:6])
last = fs.L["V_USER"] - 1 + n - 1
end_page = (last + fs.HALF) // fs.PAGE
spare = (end_page + 1) * fs.PAGE - fs.HALF - 1 - last
name = f"{src.parent.parent}/{src.parent.name}" if src.stem == "main" else f"tests/{src.stem}"
print(f"{name}\t{n}\t{end_page}\t{spare}")
```

The run, from the checkout's root. `$CLEAN_ONE` is the script's path, `$CACHE` must not exist yet, and `$OUT` names the table:

```sh
set -e -o pipefail
mkdir -p "$CACHE"
one() {
  w=$(mktemp -d)
  TRYLOBITE_CACHE="$CACHE" TRYLOBITE_RUST_DIR="$w" uv run --quiet python "$CLEAN_ONE" "$1"
  rm -rf "$w"
}
export -f one; export CACHE CLEAN_ONE
ls bin/*/main.rs sbin/*/main.rs tests/*.rs | xargs -P 6 -I{} bash -c 'one {}' | sort > "$OUT"
TRYLOBITE_CACHE="$CACHE" make benchmark
```

Each work directory holds about 140 MB while its program builds. Six at a time take about four minutes on this machine.
