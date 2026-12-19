# The programs onto trynum (#223, migration step 4)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** every program in `bin/`, `sbin/` and `tests/*.rs` uses trynum's types and `say!`. trystd's old forms go: the `print!` family, `write_fmt`, the `Display` impls, `Line::num` and `num_right`, every binary-integer form beside a `_w` twin, and the i32 system-call forms. The twins are renamed back to std's names. Ids are read whole. The programs' baseline entries fall to zero, except the recorded exceptions and the two float programs, which wait for #251.

**Issue:** #223 (sub-issue of #210). It finishes #221's ruling 4 and #241's check 2 ("trystd makes system calls through it, with whole-word arguments and results").

**Precedent:** #221's plan (`2026-12-08-trystd-migration.md`) and #241's plan (`2026-12-09-trysys.md`). Their decisions hold here:
- strategy (A): a twin has its own body, so no program grows until it moves;
- twins are `_w`, and #223 deletes the old form and renames the twin back;
- `Word` for values, `usize` for indices, `DWord` for the clock and for values past a word, `B32`/`B64` where binary by nature;
- `Debug` only in host tests (ruling 10);
- the 1% benchmark line applies to each PR against its own base on main.

## Owner's decisions (2026-12-10)

The plan offered ten decisions. The owner replaced the first and accepted the rest as recommended.

1. **The float programs leave #223.** `bin/rsqrt` and `bin/rmandel` stay as they are, with their 19 floats in the baseline (14 in `rmandel`, 5 in `rsqrt`). They move later to a new `trynum::Float`, built on the machine's native ternary floats (detrytus isa.md 7.11), not the binary coprocessor. That work is trylobite#251, which depends on detrytus#118 (translator builtins for the 7.11 instructions). `rsqrt`'s edge to trystd still moves (decision 12).
   - *Done in #263 (#269, merged during PR 4):* `rsqrt` and `rmandel` draw in `trynum::Float`, and every Rust build refuses the binary float coprocessor (`ll --no-binary-float`).
2. **The old forms go as they lose their last caller.** Each PR deletes every old form, `Display` impl and print-family path it left with no caller, and those forms' pins in `tests/redges.rs`. The full suite builds every program, so the compiler proves no caller is left. PR 8 deletes the rest, the i32 system-call forms with them, then renames every twin back in one sweep. The `_w` suffix makes that sweep a mechanical rename the compiler checks.
3. **Ids widen in a PR of their own (PR 3).** It moves every caller of `users::` and of the id readers. It reads `Cred`, `Passwd`, `Group` and `Metadata`'s ids whole, through `Words::word_w`. It lifts the 0..=i32::MAX refusal in `setresuid_w`, `setresgid_w`, `chown_w` and `setgroups_w`, and deletes `users`' old forms. This is the change where a mistake reads as root, so it gets its own review.
4. **#206 is its own small PR, any time before PR 5 (sh).** A behaviour change with its own tests stays out of a migration whose rule is "no output changes".
5. **`run` returns a `Word`.** 77 programs have `fn run() -> i32`, a counted `i32` in every program. trystd gets `impl Termination for Word`, and `_finish` exits through `process::exit_w`, so the code reaches the kernel whole. Measured naively, through `to_i32`, it cost `substgrab` 56 trytes. PR 1 measures both exit paths and takes the smaller. trystd's unused `ExitCode(i32)` went in PR 1. In PR 1, `Termination for Result<T, E>` also changes its bound from `E: Display` to `E: io::Piece`, and `process::Message` gets a `Piece` impl, so `main!` stops printing through core::fmt.
   - *Found in PR 1 (2026-12-11):* `exit_w` does not send a code whole. It sends 1 for a code past an i32, on purpose: the parent's `ExitStatus` reads an i32, so 2^32 would read as 0, success. A whole exit code needs a whole reader, as the ids do. PR 1 keeps 1 past an i32. The owner decided whole exit codes go in PR 3, beside the ids: `ExitStatus` stores a `Word`, and `exit_w` exits whole.
   - *Measured in PR 1:* with `run` returning a `Word` in a scratch edit of `echo`, `grep` and `substgrab`, a `Termination for Word` that cut the code with `to_i32().unwrap_or(1)` cost +56 trytes on each; one that exited through `exit_w`, +128. Both paid for a call rustc could not see through, and a `Word` crosses a call as two limbs. Marked `#[inline]`, the `to_i32` form costs nothing: the three are the base's size, byte for byte, whether `run` returns an `i32` or a `Word`. So `report` keeps its `i32`, and `_finish` is unchanged. A `report` returning a `Word` cost +88 on the same three. Inlining `_finish` as well took 20 to 40 trytes off every program but added 0.11% to the benchmark, so it is left out.
   - *Changed in PR 1, agreed by the owner:* not `E: Piece`. A `Piece` writes an `io::Error` without the number `Display` adds for a code it has no name for (`system error -77`). So `Termination` gets two concrete impls instead, for `io::Result<T>` and `Result<T, Message>`, the only error types any `run` returns. The `io::Result` one says the error through a `Line`, number included. The `Message` one stays on core::fmt for now: `fetch`, `httpd` and `ntpd` return a `Message` and carry core::fmt anyway, and a report without it only adds to them: +200 to +226 trytes each through a `Line` that cuts a long message, more to say one whole. `ntpd` has 314 to spare. It loses core::fmt in PR 6, with them, and `Message` needs no `Piece`. The unused `ExitCode` goes now rather than in PR 8, which keeps `process.rs`'s `int-binary` count falling.
6. **`Arc` in programs is a recorded exception,** for ruling 7's reason: threads share the value, and hand-written reference counting would need more `unsafe`. The programs: `ssh` (4), `sshd` (6), `telnet` (5), `telnetd` (4), `httpd` (2), `rthreads` (2), and the tests `rclone` (2) and `rstd` (3), 28 entries in all.
7. **`sh`'s `Rc` becomes a `Box`,** and a function's body is cloned when the function is called. A running body then outlives a redefinition, as the `Rc` made it. PR 5 measures a script that calls a function in a loop.
8. **A guest test program may change what it prints, together with its Python test, where the old text came from `Debug`** (`renv`'s strings and lists, `rsig`'s `Option`s), as in #221's 2b. `bin/` and `sbin/` output never changes, except `rfact`'s (below).
   - *Excepted in PR 5 (the owner, 2026-12-14):* sh's `$((...))` works on double words, and its `& | ^ ~ << >>` work trit by trit: Kleene AND, OR and XOR, negation, and trit shifts. So `$((7 << 2))` says 63, not 28, and `$((7 & 2))` says -4. docs/kernel.md gives a worked example for each.
9. **A guest test program crossing a page is reported, not a stop.** They are not shipped, and the test machine has 243 pages. `tests/substgrab` has 6 trytes spare and will cross.
10. **#237 lands before PR 4 (the small tools), not before PR 1.** The scratch measurements (Baseline, below) show that `emit(Word)` is already 64 trytes smaller than `Line::num` in `ssh`. In `wc`, the growth came from `Word` counters, not from printing.
11. **`ssh`, `sshd` and `ssh-keygen` may grow, page crossings included.** Each PR still reports their sizes and pages before and after. Every other crossing in `bin/` or `sbin/` stops the work, `head`, `su` and `ntpd` included.
   - *`su` and `ntpd` were excepted in PR 3 (the owner, 2026-12-12)* when they crossed: `su` by reading ids whole, `ntpd` by the whole `Server::pid`. *Removed in PR 4 (the owner, 2026-12-12):* on detrytus a633d02 (d046b58) both fit their pages again, `su` at 29,168 and `ntpd` at 27,944.
   - *Next likely stop:* `grep`, with 29 trytes to spare after PR 3. Then `head` (185) and `wc` (453).
   - *Watch after PR 4 (on a8b3737, detrytus 011a29d):* `su` 390 trytes to spare, `grep` 661, `head` 793, `wc` 857, `uptime` 945.

12. **`rsqrt`'s edge to trystd moves in PR 4 (the owner, 2026-12-10).** `rsqrt` printed with `println!` and `eprintln!`, and its `run` returned an `i32`, all of which PR 8 deletes. So PR 4 changes only how it talks to trystd: `run` returns a `Word`, the usage line uses `esayln!`, and the float line is formatted into a `String` with `write!` and written with `write_all`. Its output stays byte-for-byte the same. Its floats and their formatting stay counted against `rsqrt` until #251. `rmandel` needs nothing: it writes with `write_all` and returns an `io::Result`, which PR 1 keeps.
   - *Overtaken by #263 (#269):* main's `rsqrt` returns a `Word`, says its usage with `esayln!` and prints its `Float`s with `sayln!`, without core::fmt. That is all of this decision, so PR 4 leaves `rsqrt` as main has it, and its `format!` (the owner's choice of 2026-12-12, over `write!`) went with the rebase.

13. **PR 6 is two PRs (the owner, 2026-12-15).** PR 6a: trystd's `Duration`, `HartInfo`, and the time calls PRs 3 and 4 left behind (`svcd`, `svctl`, `svcparent`, `top`). PR 6b: the `sbin/` programs, with `ntpd`'s core::fmt in one piece.
14. **`Duration` keeps its seconds in a `Word` (the owner, 2026-12-15),** and its nanoseconds in a `Word`, 0 to 999,999,999. Its API takes and gives words where std's takes and gives a `u64` or a `u32`, with std's names: `new(Word, Word)`, `from_secs`, `from_millis`, `from_micros` and `from_nanos` take a word, `as_secs`, `subsec_nanos` and `subsec_micros` give one. `as_micros` would give a `DWord`; nothing calls it, so it is not there yet. A word holds some 120,000 years of seconds.
15. **`HartInfo` builds its `DWord`s from the kernel's two words (the owner, 2026-12-15).** Its `time` and `started` become `DWord`s, read with `Words::time_w`. The parked branch that converted the `i64` instead was deleted.
16. **Thread stacks are measured and reported, nothing committed (the owner, 2026-12-15).** At c9bbf70, httpd with `workers=2` over seven requests (200, 404, 301, a 408,000-byte file, HEAD, 304) used 194 trytes of its logger's stack and 4,575 and 3,344 of its workers', each of 16,384. Measured by painting each stack in a scratch build and reading the high-water mark at exit.
17. **`Instant` reads the clock through trysys's `call_w` (the owner, 2026-12-15).** It is a `Duration` since the machine started. trysys's call costs about 50 instructions in a program that had none; it is the word path, so it stays.
18. **tryhttp's `recheck` is a `Word` of seconds (the owner, 2026-12-15),** so tryhttp names no `Duration` and needs no trystd. httpd builds the `Duration`.
19. **`thread::sleep` keeps the start code's `u32` tick sleep (the owner, 2026-12-15),** with its arithmetic in words. Through `sleep_ticks_w` it cost about 1,400 trytes in every program that sleeps and put `tcptimeout` across a page. After decision 20 it still costs about 370 (`tcptimeout` 586 spare, `rrandom` and `httpd` +364 and +368).
20. **The word time calls pass the kernel its two words (the owner, 2026-12-15).** A `DWord` is kept as `hi × 3^27 + lo`, the two words the kernel gives and takes a time in. trynum's `DWord` gets `from_words` and `words`, which cost nothing. `sleep_until_w` and `alarm_until_w` call `SYS_SLEEP` and `SYS_ALARM` through `call_w`, and `ticks_w` and `Words::time_w` no longer multiply by 3^27. `sys::wide`, which turned a `DWord` into the start code's `i64`, went. Against c9bbf70, before and after: `svcd` +1,416 to +184, `svctl` +1,512 to +432, `svcparent` +1,364 to +304, `sleep` +1,584 to +524, `top` -828 to -2,388, `rtime` +648 to +144. `tcptimeout` (+840) and `httpd` (+1,008) use none of these calls and did not change.
21. **`SystemTime` keeps its seconds and nanoseconds in words (the owner, 2026-12-16).** The kernel's clock and the file server already give both as words. `now()` reads `SYS_CLOCK` through `call_w`, and the start code's `clock`, which split the seconds for an `i64`, went. `fs` reads and writes stat times in words. The `i64` forms clamp to a word until they lose their last caller (decision 2). Measured against 73af877 with no program changed: 102 of 106 programs smaller, by 13,467 trytes in all (most by 40, those that read file times by about 240, `sh` by 576); `rclock` +192, `ntpd` +100, `ntpsd` +96 and `date` +76, which still call the `i64` forms. Subset: `time.rs` int-binary 45 to 38, `fs.rs` 66 to 63. The same clock reads in words cost more with `i64` seconds kept: `ntpsd` 7,618 against 7,422, `ntpd` 27,476 against 27,376, `httpd` 65,878 against 65,422. Two edges accepted: a `SystemTime` holds ±H27 seconds (some 120,000 years) instead of an `i64`'s range, and a clock reading of exactly -28 s (`E_INTR`) is read again, as trysys remakes a call a signal cut short, for at most a second.
22. **`ntpd`'s errors are `&'static str`, said through a `Line` (the owner, 2026-12-16),** with no `process::Message`. Every error it gives is fixed text. So `Message`'s report without core::fmt is measured with `httpd` and `fetch`, not `ntpd`.
23. *Superseded by decision 25.* **`tests/redges`' time pins keep `DWord::new` at run time until PR 8 (the owner, 2026-12-17).** They hold `time_w` and `SysInfo::time_w` to the `i64` forms PR 8 deletes, and go with them. Measured against 76,461 trytes: joining the two words into an `i64` makes it 74,485 (-1,976) but names an `i64`, raising its `int-binary` from 0 to 1; comparing in decimal keeps the subset but makes it 76,797 (+336), as `DWord`'s decimal writer outweighs the split.
24. **`Handler::Catch` takes a `fn(Word)` (the owner, 2026-12-17).** A handler gets the signal's number as a `Word`: trystd's `run` turns the kernel's number into one before the call. Chosen in PR 7 over keeping `fn(i32)` until PR 8, and over closures in the test programs, which only hide the `i32` from the subset check while the handler still gets one. The callers in `bin/` and `sbin/` are `|_| {}` closures and need no change.
25. **The old time forms go in PR 7, under decision 2 (the owner, 2026-12-17).** This supersedes decision 23's `i64` pins. `rtime` and `rstd` were the last callers of `Words::time_i64` and `SysInfo::time`, so they go with their pins, and `tests/redges` prints `time_w`'s value instead. That brings `DWord`'s decimal writer: `redges` is 77,621 trytes, +1,104, with 10,954 to spare. PR 8 would have had to pin the value this way anyway.
26. **Fields a program reads become getters (PR 8, 2026-12-18).** `ProcInfo` (`parent`, `pages`, `cpu`, as words; `state` stays a field), `HartInfo`, `FsStats` and `Utc` keep their fields private and give words. `Utc` still works its calendar out in an `i64`; `clamp` brings it to a word, with a host test at both ends.
27. **Values a program holds are words (PR 8, 2026-12-18).** `Group::Of` holds a `Word`, and `Group::of` refuses a number past an `i32`, as no process has one; an `Of` made by hand past an `i32` is E_NOPROC, not the group it would be cut to (`tests/redges`, seen failing with the cut). `signal::NAMES` pairs words with names. `SigSet` keeps its bits in an `i32` inside.
28. **`signal::alarm` stays on the start code's `alarm_ticks` in PR 8 (2026-12-18).** It takes a `Word` of ticks; one no `u32` holds is `E_INVAL`, as before. Moving it to trysys, adding to `sys::ticks()` as a `DWord`, is PR 8b's (decision 31).
29. **The range checks stay (PR 8, 2026-12-18).** `spawn_image`, `signal`, `kill`, `raise`, `kill_group`, `process`, `hart` and `read_log` still refuse an argument past an `i32` themselves, as the kernel holds those numbers in 32 bits.
30. **`SocketAddrV4` takes and gives a port as a `Word` (PR 8, 2026-12-18).** `new(ip, port)` is `None` for a port past a `u16`, and `port()` is a `Word`. The `(Ipv4Addr, u16)` `ToSocketAddrs` impl stays.
31. **The library's calls move to trysys in a PR of their own, 8b (the owner, 2026-12-18).** The port touches the benchmark's hot path, so PR 8 leaves how trystd makes its calls alone: the start code's `sys`, `sysu`, `sys_more`, `word_at` and `alarm_ticks` stay, and so do the library's calls through them, as crate-private `_i32` forms where a twin's name would collide. PR 8b ports the calls, deletes the forms and the start code's entries, and owns #241's check 2.
32. **In PR 8b, `read`, `write` and `brk` become trysys entries (the owner, 2026-12-18; option A, `brk` confirmed).** Each passes its arguments in registers, as the start code's do, so check 2 holds with one exception, decision 19's `sleep_ticks`. Option B, `read` and `write` left on the start code, was the quick fix: it keeps the steps (+0.37%) but leaves three exceptions to check 2 (PR 8b, below).
33. **PR 8b stacks on PR 8 and starts once PR 8 is reported (the owner, 2026-12-18).** Its benchmark is measured against PR 8's head. The work on `feat/223-pr8b-trysys` (98c0c8b) is material, not its base.
34. **The library's own i32 forms take an `_i32` suffix (the owner, 2026-12-18).** Where a twin's std name would collide with a crate-private form PR 8 keeps for the start code (`sys::call_i32`, `Server::pid_i32`, `OwnedFd::raw_i32`, ...; step 2 lists them), that form takes the suffix. PR 8b deletes every `_i32`.
35. **In PR 8b, trysys declares `read`, `write` and `brk` with their register types (the owner, 2026-12-19).** The owner's rule: measure trystd holding descriptors as `Word` (`OwnedFd(Word)`, `read_fd(Word)`), with trysys's three taking and giving words and one `to_i32` inside; take it if `make benchmark` is within 1% of PR 8's head and `bin/su` keeps its page, else declare the entries in trysys's `unsafe extern "C"` block, as `pub fn read(fd: i32, buf: *mut u8, n: usize) -> isize` and the like, which trystd calls with the `i32` and `usize` it holds. Measured against PR 8's head (c74a49b: 154,226,751 steps, `su` 29,224 trytes), fresh caches: words, 155,488,663 (+0.82%), `su` 29,592, 66 past its page, so not taken; the extern entries, 153,970,026 on two runs (-0.17%), `su` 29,416 with 110 to spare. Moving descriptors to words waits for a faster translator, beside #112, as #336. Every word conversion is the cost: the first `Word`-typed wrappers, converting an `i32` descriptor in and an `isize` out, came to 158,120,677 (+2.5%).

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

Builds no longer depend on the checkout's path (#248, fixed in 6af70fc). Before that fix, the same commit built at two paths differed by up to about 40 trytes, and the program cache served one path's build to another. Measure anyway:
- **clean**: an empty `TRYLOBITE_CACHE`, and a fresh Rust work directory for each program;
- from **one checkout path** for a PR's base and head, recorded with the table;
- with **the pinned detrytus**: install `detrytus.rev`'s commit and point `DETRYTUS` at it. `tools/fs.py`, `tests/kernel.py` and `tools/benchmark.py` read it. A `detrytus` on the PATH may be older than the pin (on 2026-12-11 it was 9772609 against the pin 80c16b9).

Treat a program within about 60 trytes of its next page as at risk.

- Measure at the PR's base on main, then at its head, from the same checkout path, with the scripts in the Appendix.
- Sizes: every program of `bin/`, `sbin/` and `tests/*.rs`, as trytes, the page its image ends in, and the trytes to spare before the next page. Pages follow the kernel's rule (`kernel/rust/trykern/src/mm.rs:594`): an image's first `EXEC_LOW` (9,843) trytes share the process's own page, and each further 19,683 trytes take a page more.
- Benchmark: `make clean`, then `TRYLOBITE_CACHE=<that run's cache> make benchmark`. Check that the cache gained no entry. A new entry means make built a program in a reused work directory, so the run does not count.
- Report in the PR: the benchmark before and after, and every program whose size changed, with its spare room.

## Stop conditions (every PR)

Stop and go back to the owner when:
- a program of `bin/` or `sbin/` ends in a later page than at the PR's base, except `ssh`, `sshd` and `ssh-keygen` (decision 11; decision 9 for `tests/*.rs`);
- `make benchmark` is more than 1% over the PR's base;
- a subset count rises, other than a raise the owner has agreed;
- output changes in a way this plan does not name.

## Baseline (064ff5d, 2026-12-11)

Measured again after #248, #247 and #254 (detrytus.rev to 80c16b9) merged. The plan was first written at c46fdaa.

- `make benchmark`: **183,438,505 steps** (191,528,948 at c46fdaa; detrytus#112's steps 1 and 2 took 4.22% off).
- Kernel code: 51,500 trytes.
- Every program built clean, at one checkout path, with detrytus 80c16b9. The full table stays outside the repository with the measurement notes. Each PR measures its own base again.
- Against c46fdaa, 47 programs changed size and none changed page: `fsck` +256, `sshd` +168, `ssh` +152, `telnetd` +152, `rclock` +140, `rclone` +132, `telnet` +120, `rthreads` +116; `rtrynum` −1,616, `redges` −128, `httpd` −96; the rest by 60 or less.
- Subset counts (`tools/rust-subset-baseline.txt`), unchanged since c46fdaa:
  - `bin/`: `int-binary` 506, `fmt-macro` 51, `alloc-other` 19, `float` 19, `derive-debug` 3, `core-fmt` 2, `unsafe-no-safety` 1.
  - `sbin/`: `int-binary` 191, `fmt-macro` 57, `alloc-other` 15, `core-fmt` 2, `unsafe-no-safety` 2.
  - `tests/`: `fmt-macro` 105, `int-binary` 127, `alloc-other` 5.
  - The libraries' recorded exceptions that #223 removes: `trystd` `int-binary` 487 (including the hand raise of `sys.rs` from 77 to 82), `core-fmt` 37, `fmt-macro` 10; `tryhttp` `int-binary` 35, `core-fmt` 4, `fmt-macro` 8; `trysvc` `int-binary` 1; `tryssh` `int-binary` 42. `Arc` (`alloc-other`) stays.

The tightest programs (trytes to spare before the next page). Every size in this plan is the image: the program file's length less its 6-tryte header, which is what mm.rs:594's page rule counts. `ssh`'s file is 147,630 trytes.

| Program | Image trytes | Spare | Its PR |
|---|---:|---:|---|
| bin/ssh | 147,624 | 0 | 2 |
| tests/substgrab | 9,837 | 6 | 7 |
| sbin/ntpd | 29,212 | 314 | 6 |
| bin/su | 29,112 | 414 | 3 |
| bin/ssh-keygen | 68,346 | 546 | 2 |
| bin/grep | 9,294 | 549 | 4 |
| bin/head | 9,138 | 705 | 4 |
| bin/rmandel | 9,014 | 829 | #251 |
| bin/wc | 8,870 | 973 | 4 |
| tests/rheap | 8,743 | 1,100 | 7 |
| bin/mv | 8,469 | 1,374 | 4 |
| tests/dirgrab | 8,316 | 1,527 | 7 |
| sbin/ifconfig | 8,234 | 1,609 | 6 |
| tests/svcwho | 8,222 | 1,621 | 3 |
| tests/modegrab | 7,912 | 1,931 | 7 |

`ssh` fills its eighth page exactly (`EXEC_LOW` + 7 × 19,683), so any growth crosses; decision 11 allows it. `passwd` has 2,789 spare, `sshd` 6,411. Every other program has more than 2,000.

**Scratch measurements** (c46fdaa, detrytus 9772609, clean builds, not committed). They were built in a scratch worktree at another path than the base, before #248's fix, so each figure may be off by about 40 trytes. detrytus has changed since (80c16b9 carries an i64 in a word), so a `Word`'s cost may have changed too. Each PR measures its own. They give the size estimates below:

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
| 1 | `rmandel` and eight test programs shrink; nine test programs grow, none across a page: `tcptimeout` +1,800, `tcplimit` +800, `rclone` +605, `tcpfill` +545, `tcpthreads` +535, `rcclone` +473, `rstd` +400, `rsig` +214, and `rsay` +2,656 for its new lines. | none |
| 2 | `ssh` +100 to +300: the exit code (+56), the window count as a `Word` in tryssh's channel, and the port (−64). `B32` costs nothing (`repr(transparent)`). `ssh-keygen` +50 to +250. | `ssh` (0 spare) crosses at its first tryte of growth, which decision 11 allows. `ssh-keygen` (546) may cross, also allowed. |
| 3 | `su` +100 to +400: the exit code, and `Cred` and `Passwd` with `Word` fields. The other id programs have room. | **`su` (414).** |
| 4 | `wc` +424 (measured). `head`'s counts as `Word`, +200 to +400. `grep` about +60. `rfact` likely shrinks: `u128` and core::fmt go. Benchmark: `wc` alone is +0.22%. | **`head` (705)**, `grep` (549), `wc` (549 after). |
| 5 | `sh` has 13,211 spare, so no page risk. The benchmark runs through `sh`. | the benchmark |
| 6 | `ntpd` sheds core::fmt only if all of it goes in this PR (`format!`, `println!`, `Message`'s `Display`, `Duration`): thousands saved. | `ntpd` (314) if its core::fmt is split across PRs |
| 7 | Test programs shed core::fmt. | `substgrab` (6) crosses (decision 9) |
| 8 | Renames and deletions: no size change expected. | none |

## The pull requests

Eight PRs, in order. Each starts from main after the previous one merges, because they all touch the baseline, `tests/redges.rs` and trystd's old forms. The order puts the tightest programs first: SSH (`ssh` 0 spare, allowed to cross by decision 11), then ids (`su`, 414 spare).

Every PR runs the full gate (below), measures as above, and lowers the baseline with `uv run python tools/subset.py --update`. Every PR also deletes the old forms it left with no caller (decision 2), with their pins in `tests/redges.rs`.

Done for every PR:
- its programs' entries in `tools/rust-subset-baseline.txt` are gone, except the recorded exceptions;
- the programs call no old form;
- the output is unchanged, except what the PR names;
- no stop condition is hit.

### PR 1: what the programs need from the libraries

Nothing moves yet. This PR adds what the later PRs need. It starts after #248 and #247 have merged, from a base measured afresh then: both change program sizes.

**Files:**
- `crates/trynum/src/word.rs`, `dword.rs`: `AddAssign` and `SubAssign`, since counters use `+=`; `DWord::write_decimal`. Host tests beside `Word`'s decimal test, against `format!` at the edges (0, ±1, ±`Word::MAX` ± 1, ±`DWord::MAX`, 25!) and over a seeded spread.
- `crates/trystd/src/io.rs`: `impl Piece for DWord`.
- `crates/trystd/src/process.rs`: `Termination for Word`, `io::Result<T>` and `Result<T, Message>`. The `Word` and `io::Result` reports drop core::fmt; the `Message` report keeps it until PR 6 (decision 5 and its notes).
- `tests/rsay.rs` with `tests/test_say.py`: `DWord` pieces, checked against Python.
- `tests/rexit.rs` with `tests/test_exit.py`: what sh reports for each kind of `run` result. A `Word` code past an i32 exits 1, never 0; an `io::Error` says its number when it has no name; a `Message` past a line is said whole.

- [x] **Step 1:** Write the tests. See each fail for the intended reason.
- [x] **Step 2:** Implement. Measure the two exit paths (`to_i32`, `exit_w`) on `substgrab`, `echo` and `grep`, and keep the smaller.
- [x] **Step 3:** Run the gate and measure.
- [x] **Step 4:** Commit: `feat(trystd): what the programs need to move onto trynum (#223)`.

**Rebased on #256 (decided by the owner, 2026-12-11).** PR 1's gate failed `test_integers_at_their_edges`: the kernel refused a system-call buffer that crossed a page, and `os::process`'s buffer did. #256 fixed the kernel, and PR 1 was rebased onto it, at d37c95f. #256 changed no program's size, and the benchmark went to 183,176,554 steps and the kernel's code to 52,667 trytes. Against d37c95f, PR 1 leaves the benchmark the same, `bin/` and `sbin/` the same except `rmandel` (−2,851), and moves four test programs down a page. `rpipe` has 4 trytes to spare and `tcptimeout` 413: risks for PR 7.

### PR 2: SSH

**Files:**
- `crates/trynum/src/binary.rs`: `B32::from_usize` and `B32::to_usize`, for lengths and counts on the wire (the owner's decision, 2026-12-11). PRs 6 and 7 use them too, for tryhttp and the network programs.
- `crates/tryssh/src/*.rs`: 33 `u32` to `B32` (the wire API: `Writer::u32`, `Reader::u32`, the message constants, `Link`, `parse_data`, `disconnect`); `Window::space` and its arithmetic in `channel.rs` to `Word`. The cipher's nonce needs no `B64`: it is four zero bytes, then the `B32` sequence number's four; `seek` takes a `usize`.
- `bin/ssh/main.rs`, `sbin/sshd/main.rs`, `bin/ssh-keygen/main.rs`: whole, except sshd's owner check (`meta.uid() as u32`), which is PR 3's.
- `docs/rust-subset.md`: the `Arc` exception extended (decision 6).

- [x] **Step 1:** Check that the suite's ssh tests (`tests/test_ssh*.py`) cover the window's arithmetic. If not, add a test that sends more than one window's worth through a channel, and see it pass at the base.
  - *Done:* none did. `test_a_channel_carries_more_than_its_window` sends 1,100,000 octets with `ssh 10.0.0.2 wc < big`, on a 250-block disk. On 3 harts it takes about 80 s, the suite's slowest; the owner kept it rather than add a test-only window to tryssh (2026-12-11).
- [x] **Step 2:** Change tryssh and the three programs together.
- [x] **Step 3:** Measure the three programs, and report their sizes and pages before and after. A crossing is allowed (decision 11).
  - *Measured against ea15d45, after review (the `_w` twins and the port test):* `ssh` 147,624 to 148,364 (+740), across a page; `sshd` 160,896 to 162,104 (+1,208), 5,203 to spare; `ssh-keygen` 68,346 to 68,594 (+248), 298 to spare. No other program changed. `make benchmark` 183,176,579 steps against 183,176,554.
  - `ssh-keygen` is down to 298 spare: a risk for the next PR that touches it.
  - *Known limit:* `cargo test` cannot run in `crates/tryssh` ("duplicate lang item `panic_impl`": trystd turns its panic handler off only for its own tests). tryssh has no host tests, so it is tested from inside, by `tests/test_ssh*.py`. Not fixed in this PR.
- [x] **Step 4:** Run the gate. Commit: `refactor(tryssh): SSH integers as B32 and Word, with ssh, sshd and ssh-keygen (#223)`.

### PR 3: ids, whole

**Files:**
- `crates/trystd/src/users.rs`: `Cred`, `Passwd` and `Group` hold `Word`s, read with `Words::word_w`; `check_id`'s refusal goes; the old forms go.
- `crates/trystd/src/fs.rs`: `Metadata`'s `uid`, `gid` read whole; `chown_w` without the refusal.
- The programs, whole: `bin/chown`, `id`, `login`, `ls`, `passwd`, `ps`, `stat`, `su`, `tar`, `whoami`; `sbin/svcd`, `svctl`; `tests/asuser.rs`, `dropwrite.rs`, `svckill.rs`, `svcparent.rs`, `svcwho.rs`.
- `tests/redges.rs`, `tests/test_trystd_edges.py`: the pins below.
- *Decided (owner, 2026-12-11):* exit codes whole, in the same way. `ExitStatus` reads the code as a `Word`; `code()` gives 1 for one past an i32; `exit_w` and `Termination for Word` then exit whole.
  - *Corrected in PR 3:* `tests/test_exit.py` does not change. sh reads `code()`, which gives 1 past an i32, until PR 5 moves it, so it still says `exit 1`. `redges`'s `exit_w 2^32 code_w` carries the proof instead (1 before, 4294967296 after).
  - `Termination for Word` returns a code an i32 holds through `main`, as before, and exits through `exit_w` only for one past it (88 trytes in `su`), since `main` returns an i32.
- *Decided (owner, 2026-12-12):* `Server::pid` reads a server's version whole, with `call_w` and `more_w`. Cut to an i32, a server registering 2^32 + 5 passed for protocol 5. No server registers a version past an i32 today (all are small constants), so this is a pin, not a live bug. `redges` checks it: "Server 5 of 2^32 + 5" is no such process.
- *Deferred to PR 6 (the owner, 2026-12-12):* the time calls of `svcd`, `svctl` and `tests/svcparent.rs` (`ticks`, `alarm_until`, `sleep_ticks`, `GRACE`) stay on the old forms. Their word twins pull in `DWord` multiply and divide and `wide`: about 6,300 trytes each (`svcd` +8,956, `svctl` +8,532, `svcparent` +6,988, against +2,776, +2,148 and +724 without). PR 6 owns trystd's time and moves them. `svcd` keeps 1 `int-binary` entry and `svctl` 2 until then.
- *Note for later PRs:* `Word::tmax` and `tmin` are trit by trit (Kleene OR and AND), not a numeric max and min. 5 `tmax` 0 is 9. Use `Ord::max` and `min`. PR 3's tar test caught it.

- [x] **Step 1: Write the failing tests.**
  - As root, `setresuid_w` to 2^32, then `getuid_w` reads 2^32. Lift the refusal before widening the readers, and see the test read 0, root's id. That is the bug the order of this PR prevents.
  - The same for a gid, a supplementary group, and a file's owner through `chown_w` and `metadata`.
  - `register_w`'s version and `reply_w`'s value past an i32 read back whole (#223's comment).
  - *Seen red:* the setters said "invalid argument" at the base. With the refusals lifted first, `getuid_w`, `getgid_w`, the group and the owner read 0 and 1, and `register_w` and `reply_w` gave 5 and 7.
- [x] **Step 2:** Widen the readers, then lift the refusals.
- [x] **Step 3:** Move the programs. `su`, `passwd`, `login` and `sshd` compare with `ROOT_W`.
- [x] **Step 4:** Measure `su` first. Run the gate. Commit: `feat(trystd): ids read and set whole, with their programs (#223)`. The body names ids past an i32 as an intended change.
  - *Measured against a6c2536:* `su` 29,112 to 30,624 (+1,512), across a page (decision 11). `ntpd` 29,212 to 29,664 (+452), across a page (decision 11, until PR 6). `ssh-keygen` 68,594 to 69,258 (+664), across a page. `ssh` +560 and `sshd` +984 stay in their pages. Most programs that look up a server grow +444 to +456 (`Server::pid`); the moved programs grow most: `svcd` +2,936, `svctl` +2,356, `ls` +1,716, `stat` +1,603. Least spare after: `grep` 29, `head` 185, `wc` 453, `mv` 790. Test programs crossing (decision 9): `rpipe`, `substgrab`, `tcptimeout`.
  - `make benchmark` 183,234,421 steps against 183,176,579 (+0.03%). `int-binary` fell in 22 files; `users.rs` reached 0.

### PR 4: bin/, the tools and toys

Every program of `bin/` that PRs 2 and 3 did not move, except `sh` and `rmandel` (decision 1); `rsqrt` only at its edge to trystd (decision 12). Tasks run tightest first, so a crossing shows early: `grep`, `head`, `wc`, `mv`, `touch`, `printenv`, `chmod`; then the benchmark's `rsort` and `tee`; then the toys `rfact` and `rthreads`; then the rest: `cp`, `date`, `df`, `diff`, `dmesg`, `echo`, `fail`, `fetch`, `find`, `free`, `hello`, `host`, `kill`, `less`, `nc`, `ping`, `sleep`, `sort`, `spin`, `stty`, `telnet`, `top`, `uname`, `upper`, `uptime`, `vi`, `xargs`.

Depends on #237 (decision 10).

- [x] **Step 0 (decided by the owner, 2026-12-11):** Before any `{e}` moves to `&e`, `Line::error` (Piece for `&Error`) adds " N" for a code with no name, as Display's "system error N" does; without it, each move drops the number. The `description() == "system error"` test in process.rs's `io::Result` report goes, since `Line::error` does it. Measure what it costs each program that already writes `&e`, and `make benchmark`, both against PR 4's base, and report both before step 1.
  - *Measured as first written (2026-12-12):* saying the number through `Word`'s decimal printer cost every program that writes an error about +450 trytes, since most never printed a number. `grep` and `head` crossed their pages and `wc` kept 5 to spare.
  - *Decided D (the owner, 2026-12-12):* no decimal printer. Every error code is -1 to -30, and trystd names all but one: `E_AGAIN`, -27. (-1, -2 and -3 are shared by several codes, but each already has a name, so Display never said them as numbers.) That one is a fixed string, "system error -27", in `Error::message`. A code in no table, which nothing returns, says plain "system error". The `description() == "system error"` test in process.rs's report goes. `tests/rexit.rs`'s "odd" error moves from the made-up -77 to `E_AGAIN`, so `tests/test_exit.py` reads "system error -27".
  - *Measured against e4c9b6f:* every program that writes an error +16 (`grep` 13 spare, `head` 169, `wc` 437); test programs that only report through `main!` 84 to 1,517 smaller (`tcptimeout` back under a page). No crossing. `make benchmark` 183,234,421 steps, the same.
- [x] **Step 1:** Port each program: values to `Word` or `DWord`, `Line::num` and the print family to `say!`, `run` to `Word`. Mind the 511-byte sites (`rsort`, `date`). Commit per cluster, measuring as each lands.
  - The 511-byte sites write whole: `rsort` and `tee` with `write_all`, `date` from a `Vec`. A new test gives `date` a 720-byte FORMAT; it failed when written through a `Line`.
  - `process.rs` gains `Piece for &Message`, so a program says its own message on a `Line` without core::fmt.
  - *Deferred to PR 6:* `sleep`'s `Duration` arithmetic (7 `int-binary` left) and `top`'s pacing (`sys::ticks`, `sleep_until`, `PERIOD`; 1 left), as PR 3 did for `svcd`.
  - `top` reads through trystd's `os` twins rather than raw calls. `top -n 2` costs about 649,000 steps more than an `echo` session, against 311,000 at the base (a8b3737), mostly `os::process_w` over 243 slots.
  - `uptime` +4,496 prints its clock's ticks, a `DWord`. Reading the clock costs most of it, not printing (see PR 6). A word cannot hold the ticks: 3^27 is about a day at 43 million a second.
- [x] **Step 2:** `rfact` to `DWord`, up to 25!, with `tests/test_rust.py`. `rsqrt`'s edge to trystd (decision 12), checked by `tests/test_rust.py`'s unchanged expected output.
  - `rfact 26` is refused. `rfact 25` takes about 10 times the steps of the u128 version, through `DWord`'s 128-bit division per digit (#112); its test has a 20,000,000-step budget.
  - `rsqrt`: nothing left to do after #263 (decision 12).
- [x] **Step 3:** Run the gate. Commit per cluster, for example `refactor(bin): small tools onto trynum and say! (#223)`.
  - Rebased onto d046b58 (#268, division by zero traps): PR 4 adds no `wrapping_div` or `wrapping_rem`. Then onto a9e914d (#269, detrytus 06ccb37): PR 4 adds no `f32` or `f64`, and every program builds with `ll --no-binary-float`. Then onto 0bc6964 (#271) and a8b3737 (detrytus 011a29d), with no conflict. #291's page test (#270) then asked for lower records: `kill` and `rfact` take no page past their own, and `vi` one, not two.
  - *Measured against a8b3737, on 011a29d:* no crossing. Least spare: `su` 390 (-32), `grep` 661 (+20), `head` 793, `wc` 857, `uptime` 945. Grew most: `uptime` +4,496, `top` +3,768, `nc` +896, `rthreads` +637, `ping` +460. Shrank most: `date` -3,923, `vi` -3,681, `xargs` -3,142, `tee` -2,956, `kill` -2,841, `rfact` -2,413, `rsort` -2,332.
  - `make benchmark` 152,697,082 steps against 163,013,856 (-6.3%). Nearly all of it, -10.23M of -10.32M, is the `rsort` and `tee` commit (measured commit by commit on 06ccb37 and on 011a29d): `rsort` wrote each of some 20,000 lines with `writeln!` through core::fmt, and now with `write_all`, about 500 steps a line. On a633d02 the gap was -2.8%; why it widened since is not traced. Suite 2,554 passed. `int-binary`, `fmt-macro` and `core-fmt` only fell.

### PR 5: sh

After #206 (decision 4).

**Files:** `bin/sh/*.rs`: 167 `int-binary` (indices stay `usize`, values become `Word`); `Rc` per decision 7; the three `derive(Debug)` in `lex.rs` to `cfg_attr(test)`; a `SAFETY` line for `EDITOR` in `main.rs`.

- [x] **Step 1:** Add a test that calls a shell function in a loop and redefines it while it runs. See it pass at the base.
- [x] **Step 2:** Port module by module: `lex`, `parse`, `expand`, `glob`, `arith`, `vars`, `run`, `builtin`, `edit`, `out`, `main`. Run `tests/test_shell*.py` after each.
  - `$((...))` and `test`'s comparisons on `DWord`, with the trit operators (decision 8). On an `i128` `DWord`, `$((5 + 5))` cost 274,182 steps and sh crossed a page. #299 made `DWord` two words first.
  - `close_strays` runs only after a pipeline of two or more commands: a word `close` costs more than an i32 one, and it made about 78 per command. Command substitution writes to a file, and sh has no here-documents, so neither makes a pipe.
- [x] **Step 3:** Measure the benchmark, and the function test's steps.
  - *Measured against 66405b7:* the benchmark 153,167,574 to 153,183,877 steps (+0.011%). The function test's script 9,194,863 to 6,466,205 (9,916,904 before `close_strays` changed). `$((5 + 5))` 10,835 to 11,666.
  - sh 93,095 to 105,423 trytes (+12,328): the port +7,164, `DWord` arithmetic +5,156, `close_strays` +8. It stays in its recorded pages with 2,835 to spare. No 128-bit helpers in its assembly.
  - `int-binary` 167 to 0, `derive-debug` 3 to 0, `alloc-other` 8 to 0, `unsafe-no-safety` 1 to 0.
- [x] **Step 4:** Run the gate. Commit: `refactor(sh): onto trynum and say! (#223)`. The arithmetic and `close_strays` are commits of their own.

### PR 6a: trystd's Duration and the time calls

Decisions 13 to 20.

**Files:**
- `crates/trystd/src/time.rs`: trystd's own `Duration`, in place of core's (decision 14). Its callers in `net.rs`, `thread.rs` and `io.rs` change with it, as do the `Duration` lines of `bin/sleep`, `top`, `uptime`, `tests/rrandom.rs`, `rsay.rs`, `rstd.rs` and `tcptimeout.rs`.
- `crates/trystd/src/os.rs`: `HartInfo` (decision 15).
- The time calls PRs 3 and 4 left on the old forms: `sbin/svcd`, `svctl`, `tests/svcparent.rs` (PR 3), and `bin/top`'s pacing (PR 4).

- [x] **Step 1:** Pin `Duration`'s edges (`new` carrying nanoseconds into seconds, the `from_` counts, the subsecond parts, adding and taking away) in trystd's host tests, at the base, before changing it.
- [x] **Step 2:** Implement, with `cargo test` in `crates/tryhttp` and `crates/trystd`.
  - `Duration` is never negative: `new` and `from_secs` panic below zero, as std's `new` does past its most. `new` borrows for negative nanoseconds.
  - `Instant` reads the clock in words (decision 17). `SystemTime` keeps its `i64` seconds until its programs move in PR 6b.
  - `thread::sleep` keeps the start code's tick sleep (decision 19).
  - `Millis` writes the seconds and the milliseconds past them side by side: no product that could overflow a word. Its 10^15-second pin is past a word, so `Duration::MAX` replaces it.
  - tryhttp's `recheck` is a word of seconds (decision 18). `httpd`, `ntpd` and `tests/ntpsd.rs` change only where they touch it.
  - `tests/rclock.rs` relied on `Instant::now` leaving its nanoseconds in a thread's word 0. It makes the raw `SYS_MONOTONIC` call itself.
- [x] **Step 3:** `HartInfo`, then the two-word time calls (decision 20), then `svcd`, `svctl` and `svcparent`, then `top`. Run the gate. Commit per group.
  - trysvc's `GRACE` becomes the `DWord` that `GRACE_W` was.
  - `top`'s test now checks that each hart idles for most of a period between screens. Nothing pinned the pacing before.
  - *Measured against c9bbf70:* no crossing. Shrank: `top` -2,388 (no 128-bit helpers left), `redges` -1,312, `stat` -372, `ls` -228, `uptime` -184. Grew: `httpd` +1,008, `tcptimeout` +840 (954 spare), `rstd` +704, `rrandom` +620, `sleep` +524, `svctl` +432, `svcparent` +304, `svcd` +184.
  - `make benchmark` 153,276,283 steps against 153,275,873. Suite 2,598 passed. `int-binary` only fell: `sleep`, `top`, `svcd`, `svctl` and trysvc to 0.

### PR 6b: sbin/

**Files:**
- `crates/tryhttp`: its old forms (`http_date`, `clf_date`, `parse_http_date`, `Config::timeout`, ...) go once httpd uses the twins.
- `crates/trystd/src/process.rs`: `Result<T, Message>`'s report without core::fmt, once `fetch` (PR 4) and `httpd` carry none. Measure `httpd` and `fetch` with it (decision 22).
- The programs, whole: `sbin/ntpd`, `ntpctl`, `httpd`, `fsck`, `dhcp`, `telnetd`, `ifconfig`, `nologin`. `httpd`'s `VecDeque`s become tryhttp's `Ring`, a fixed-size queue. `fsck` gets its two `SAFETY` lines.
- `crates/trystd/src/time.rs` and `fs.rs`, `lib/rust-start.s`: `SystemTime` in words, first (decision 21). `ntpd`, `httpd` and `tests/ntpsd.rs` then read the clock through the `_w` forms.
- `tests/redges`' `SysInfo` pin still converts an `i64` with `DWord::new` at run time, which brings the 128-bit helpers.

`ntpd` sheds core::fmt only if all of it goes in this PR. Do not split it.

- [ ] **Step 1:** Port the programs, `ntpd` first and measured. Run `cargo test` in `crates/tryhttp` and `crates/trystd`.
- [ ] **Step 2:** Run the gate. Commit per program group.
  - *Measured after the `ntp` group (58f701b):* `make benchmark` 153,383,589 steps on two runs, against 153,276,289 at 73af877 (+107,300, +0.07%). `SystemTime` in words gives 153,276,363; the `ntpd` port brings the rest. The console is the same; the run takes one more timer interrupt (4,019 against 4,018). Unproven explanation: a timing shift around `ntpd`'s failed lookups, as the benchmark boots with no network. Inside the 1% gate; not chased (the owner, 2026-12-16).
  - `main!` says a `Message` in one write, whole, without core::fmt (2297d3c). `Message`'s `From<io::Error>` takes the error's description, as `main!` says an `io::Error`: a kernel code with no name now says `system error` without its number. `fetch` is 4,009 trytes smaller; `rexit` leaves a page.
  - *Measured at the end of 6b (1f64d85, on 60ea6ba):* `make benchmark` 154,537,129 steps on two fresh-cache runs, against 153,276,289 at 60ea6ba (+1,260,840, +0.82%). The detrytus pin move to 25ccdf1 (#312) changed neither count. Nearly all of it, +1,154,170, is the `Message` commit, through `sshd`, which runs at boot: it loses `write_fmt`'s fast path, comes out 136 trytes smaller and drops below 8 pages. A data-dependent loop at 0x7b2cf31 then runs about 7.9 times per entry against 3.5. It is likely fsd's `Windows::find` scanning in order (#261); the address is not mapped to a symbol. Not fixed here (the owner, 2026-12-17).
  - *Measured after review (62a5cf8):* `make benchmark` 153,383,292 steps on two fresh-cache runs, against 153,276,289 at 60ea6ba (+107,003, +0.07%). The review's fixes grew about 30 programs by 96 to 296 trytes, and `sshd` from 157,414 to 157,646, back from 8 pages to 9. That took the 1.15M steps away again.

### PR 7: the guest test programs

Every `tests/*.rs` not yet moved. The largest is `rstd.rs` (55 `fmt-macro`). Decision 8 lets `renv` and `rsig` change their Debug text together with their tests. `renv` writes its variables with `write_all`, since they can pass 511 bytes. Direct calls to `sys::call` and `sys::ticks` (`renv`, `rtime`, `rpipe`) move to `call_w` and `ticks_w`.

- [x] **Step 1:** Port, running each test's Python file as it lands. One commit per group of programs. Every program's output stayed byte for byte the same, so decision 8 was not needed.
- [x] **Step 2:** Run the gate and measure.
  - `Handler::Catch` takes a `fn(Word)` first (decision 24). Then `rsig`, `rtime` and `svcterm` port, with named handlers.
  - The old forms the test programs left go in one commit (decision 2): `fs::umask` and `get_umask`, `sys::sleep_until` with the start code's, `SysInfo`'s `time`, `pages`, `free_pages` and `processes`, `Words::time_i64`, `JoinHandle::id`, `SigSet::of`, `SystemTime::unix_seconds`, `process::id` (once #319 removed `bin/telnet`), `ExitStatus::fault`, and `Display` for `ExitStatus`, `SocketAddrV4` and `Ipv4Addr`. Their pins in `tests/redges` read the twins (decision 25). `Line::num` and `num_right` stay: `Line::ip` and `redges` call them.
  - *Measured at the end of PR 7 (5543efb, on 1133a6b):* `make benchmark` 153,399,364 steps on two fresh-cache runs, against 153,399,370 at 1133a6b (-6). The 65 non-test programs that changed are each 8 to 32 trytes smaller, -1,170 in all, mostly from the start code's `sleep_until`. `renv` (-5,651) and `rpipe` (-2,564) take a page fewer. The largest growth is `redges` (+1,104, decision 25) and `svcterm` (+592, `sleep_ticks_w`, as decision 19 found). The tightest program is `su`, 262 trytes to spare, then `rcrypto` at 440. `tests/` has no subset entries left but the recorded `Arc` exceptions (`rclone`, `rstd`).

### PR 8: the old forms go, the twins take std's names

**Files:** across trystd, tryhttp and trysvc, every program, `lib/rust-start.s`, `tools/rust-subset-baseline.txt`, `docs/rust-subset.md`, `docs/kernel.md` (it names the `_w` ids calls since PR 3), `AGENTS.md`, `CONTEXT.md`.

- [x] **Step 1:** Delete what is left: the `print!`, `println!`, `eprint!` and `eprintln!` macros, `_print`, `_eprint`, `Write::write_fmt`, the `Display` impls listed in docs/rust-subset.md, `Line::num` and `num_right`, `Termination for i32`, and every old form beside a twin. Some have had no caller but their pins in `tests/redges` since before PR 7: `SysInfo`'s `timer_interrupts`, `slots`, `harts`, `booted` and `load`, and `SystemTime::from_unix_parts` and `subsec_nanos`. `sys::alarm_until`, and `Display` for `AddrParseError` and `SystemTimeError`, have no caller at all. Then delete trystd's `call`, `callu`, `more` and `word_at`, and the start code's `sys`, `sysu`, `sys_more` and `word_at`, which nothing calls any more.
- [x] **Step 2:** Rename every twin back (`getuid_w` to `getuid`), across the tree. The compiler checks the rename.
  - *Done without the port (decisions 31 and 34):* the start code's `sys`, `sysu`, `sys_more`, `word_at` and `alarm_ticks`, and the library's calls through them, stay. The library's own forms that a twin's name would have taken are crate-private with an `_i32` suffix (`sys::call_i32`, `more_i32`, `check_i32`, `word_at_i32`, `server_call_i32`; `Server::call_i32` and `pid_i32`; `CPath::ptr_i32`; `Words::word_i32`, and `Words::ptr` as `addr`; `OwnedFd::from_raw_i32` and `raw_i32`; `fs::dup2_i32`, `is_open_i32` and `set_inherit_i32`). PR 8b deletes every one.
- [x] **Step 3:** The baseline: `sys.rs`'s hand raise goes, the `core-fmt` and `fmt-macro` exceptions go, and `trystd`'s `core-fmt` and `fmt-macro` reach zero. docs/rust-subset.md: the Today column, the recorded exceptions (`Arc`, and the float programs until #251), the printing section without the old family. AGENTS.md: the `println!` mention in trystd's list, and "#223 removes" becomes past. CONTEXT.md: an entry with the decisions and the numbers.
  - There were no float programs left in the baseline to record: #263 moved `rsqrt` to trynum's `Float`, and `float` was already 0. `trystd`'s remaining `int-binary` (241 in 14 files) is recorded instead, most of it the start-code calls PR 8b ports, with the public items that have no word form yet. `sys.rs`'s hand raise is gone with the old forms: its `int-binary` is 41, against 71 at the base and the 77 it was raised from.
- [x] **Step 4:** Check the issue's list:
  - `git grep` finds no `print!`, `println!`, `eprint!`, `eprintln!`, `write!` or `writeln!` in `bin/`, `sbin/`, `tests/` or the crates (build scripts excepted);
  - trystd makes every system call through trysys, so #241's check 2 holds.
  - *Found (2026-12-18):* check 1 holds for guest code: none prints with them. What `git grep` still finds runs on the host only, and stays: trystd's `cfg(test)` `Debug` for `io::Error` (`write!`), `trynum/tests/model.rs`'s `eprintln!`, and `std::println!` in tryfs's `power`, `model_tests` and `reserve_tests` (`cfg(all(test, feature = "std"))`); and four comments. Check 2 moves to PR 8b (decision 31).
- [x] **Step 5:** Run the gate and measure. Commit: `refactor(trystd): the old forms go; the word forms take std's names (#223)`.
  - Committed as four: the print family, the old forms, the rename, and `From<bool>`, with the docs. `make benchmark` 154,226,750 steps on two fresh-cache runs, +0.54% over 153,399,364. All 104 programs 2,058,168 trytes, -53,032: 96 shrank, 7 grew (`vi` most, +304), and `rclock`, `redges`, `rsig` and `tcplimit` each take a page fewer.

*Decided (the owner, 2026-12-12):* `From<bool> for Word` waits for this PR. It would shorten the 18 `Word::from(u8::from(...))` exit-code sites in `bin/` that PR 4 wrote.

### PR 8b: trystd calls through trysys

**Files:** `lib/rust-sys.s`, `lib/rust-start.s`, crates/trysys, every trystd module that makes a call, `tools/rust-subset-baseline.txt`, `docs/rust-subset.md`, `docs/kernel.md`, `CONTEXT.md`.

What PR 8 left (decision 31), at its head: outside `sys.rs`, 67 calls through `call_i32` (free and `Server::call_i32`; console 3, env 3, fs 14, io 4, net 9, os 4, process 13, random 1, signal 7, sync 2, thread 7), 4 through `callu` (net) and 8 through `more_i32` (io 1, net 5, os 1, process 1). At 4a8b311 the same calls were 41 `sys::call(`, 4 `callu(` and 8 `sys::more(` outside `sys.rs`, the rest through `Server::call`. Then the crate-private forms that go with them: `sys::call_i32`, `callu`, `more_i32`, `check_i32`, `word_at_i32` and `server_call_i32`; `Server::call_i32` and `pid_i32`; `CPath::ptr_i32`; `Words::word_i32` and `addr`; `OwnedFd::from_raw_i32` and `raw_i32`; `fs::dup2_i32`, `is_open_i32` and `set_inherit_i32`. And in the start code: `sys`, `sysu`, `sys_more`, `word_at` and `alarm_ticks`, with `sys::ticks` reading the clock's two words without them.

**Measured (2026-12-18, on the WIP, fresh caches).** Every call through `trysys::call`, which stores six words at `tp` for `rust-sys.s` to load, and stores and loads the answer: 163,182,721 steps, +6.4% over 153,399,364. The same with `read` and `write` on the start code's register entries: 152,865,792 (-0.35%). So the round trip costs 10.3M steps on the benchmark's pipe reads and writes, and nothing else moved measurably. With the start code's `read` and `write` and PR 8's other changes (option B): 153,970,015 (+0.37%).

**Options** (decision 32 chose A).
- **A, the long-lived fix:** `read`, `write` and `brk` become trysys entries in `lib/rust-sys.s`, each taking its arguments in registers. Check 2 then holds with one exception, `sleep_ticks` (decision 19).
- **B, the quick fix:** `read` and `write` stay on the start code's register entries, beside `brk`. It keeps the steps, but check 2 has three exceptions and the start code keeps entries trysys duplicates.

**`brk`.** The heap's `brk` (`heap.rs`) went past trysys at the base already, calling the start code in registers, so check 2 did not hold to the letter before #223. A moves it with `read` and `write`.

- [x] **Step 1:** `read`, `write` and `brk` as trysys entries, with a test each that goes red when the entry is wrong.
  - Seen red: `read_fd`'s error with its sign flipped (`cat d` says "error 7", not "is a directory", `tests/test_shell_files.py`), and a heap that never grows (`sh` says nothing). Not seen: the read entry without its E_INTR retry passes every signal, console and shell test. That retry is the start code's, unchanged since before #223, so the gap is older than this PR: #337.
- [x] **Step 2:** Port the sites above, module by module, then delete the `_i32` forms and the start code's entries.
- [x] **Step 3:** Check 2: every call through trysys but `sleep_ticks`. The baseline, docs/rust-subset.md's recorded exceptions, docs/kernel.md, CONTEXT.md.
- [x] **Step 4:** Run the gate and measure against PR 8's head (154,226,750), within 1%.
  - Against c74a49b, PR 8 rebased onto 8bfac25 (154,226,751): 153,970,026 steps on two fresh-cache runs, -0.17%. Rebased onto main at 07ccaa2, #335's merge, with the detrytus pin at 1aa3b18 (#334): the same, on both sides, steps and every size. All 104 programs 2,095,444 trytes, +36,436 (the six words every other call stores), -16,556 against 8bfac25; no program of `bin/` or `sbin/` ends in a later page. `redges` and `rsig` take back the page PR 8 saved them (decision 9). A hand-made `Group::Of` past an `i32` stays E_NOPROC, as PR 8's pin holds; the port first handed it to the kernel whole, which answered E_INVAL.
  - After the review's follow-ups: 153,970,196 steps on two fresh-cache runs, -0.17%; all 104 programs 2,095,708 trytes, +264 on the above, `tcpfill` +96 the most and `bin/sh` +72 of `bin/` and `sbin/`; `su` 29,432, 94 to spare.
  - One output changes: `TcpListener::bind_with_limit` with a limit from 2^31 to 2^32 - 1 gave E_INVAL, because the start code cut it to an i32. It now reaches ipd, which gives E_NOSPC, as its doc says. Pinned in `tests/redges.rs` (`net_words`).
  - Check 2 holds: the start code makes two calls, `sleep_ticks` (decision 19) and `_start`'s SYS_EXIT once `main` returns.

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
low = fs.L["EXEC_LOW"]  # the kernel's page rule, mm.rs:594
above = 0 if n <= low else (n - low + fs.PAGE - 1) // fs.PAGE
spare = low + above * fs.PAGE - n
end_page = fs.L["V_USER"] // fs.PAGE + above
name = f"{src.parent.parent}/{src.parent.name}" if src.stem == "main" else f"tests/{src.stem}"
print(f"{name}\t{n}\t{end_page}\t{spare}")
```

The run, from the checkout's root. `$CLEAN_ONE` is the script's path, `$CACHE` must not exist yet, `$OUT` names the table, and `DETRYTUS` is exported (Measuring):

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
make clean
TRYLOBITE_CACHE="$CACHE" make benchmark
```

Each work directory holds about 140 MB while its program builds. Six at a time take about four minutes on this machine.
