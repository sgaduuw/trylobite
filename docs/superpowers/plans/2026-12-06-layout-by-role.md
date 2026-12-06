# The repository laid out by role (#212)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Move the repository to a layout by role (crates, servers, programs) in one mechanical PR, before the #210 migration and the #226 server ports start in parallel sessions. The owner chose to do it now (2026-12-06).

**What this is not:** no code changes beyond paths. No package manifests (`pkg.toml` arrives with `pkg`, #212). No split of `include/layout.s` (its own #212 item). No crate renames. Every program builds and behaves exactly as before.

**Architecture:** `git mv` everything, so history follows the renames, then update every hardcoded path:
- the build tools: `tools/fs.py`, `tools/server.py`, `tools/kernel.py`, `tools/benchmark.py`, `tools/room.py`, `tools/toolchain.py`, the `Makefile`, `shell.s` and `demo.s`;
- the subset tools: `tools/subset.py`'s scope and the baseline's paths;
- CI (`.github/workflows/ci.yml`, including cache keys);
- the tests;
- the current docs.

Historical documents keep their old paths: `docs/superpowers/plans/*` and `specs/*` other than this plan, and dated CONTEXT.md entries. A new CONTEXT.md entry maps old paths to new.

## The mapping

| Today | After |
|---|---|
| `lib/rust/<crate>/` (trycrypto, tryfs, tryhttp, trynum, tryssh, trystd, trysvc) | `crates/<crate>/` |
| `lib/rust/start.s` (the Rust programs' start-up) | `lib/rust-start.s` |
| `lib/*.s`, `lib/*.tc` (Trice and assembly libraries) | unchanged |
| `user/rust/fsd/`, `user/fsd.s`, `user/fs_find.s`, `user/fs_sum.s`, `user/fs_copy.s` | `servers/fsd/`: `Cargo.toml`, `src/`, `fsd.s`, `fs_find.s`, `fs_sum.s`, `fs_copy.s` |
| `user/rust/ipd/`, `user/ipd.s`, `user/ip_order.s`, `user/ip_rt.s`, `user/ip_sum.s`, `user/ip_copy.s` | `servers/ipd/`, the same way |
| `user/init.s`, `consd.s`, `piped.s`, `netd.s`, `diskd.s` | `servers/<name>/<name>.s` |
| generated `user/fsd-rust.s`, `user/ipd-rust.s` | `servers/fsd/fsd-rust.s`, `servers/ipd/ipd-rust.s` (still generated and git-ignored) |
| `user/ping.s`, `pong.s`, `pingpong.s`, `demo-init.s` | `examples/<name>.s` |
| `bin/<tool>.rs` | `bin/<tool>/main.rs` |
| `bin/sh.rs` with `bin/sh/*.rs` | `bin/sh/main.rs` with its modules beside it |
| `sbin/<daemon>.rs` | `sbin/<daemon>/main.rs` |
| `tests/*.rs` (guest test programs), `tests/*.py` | unchanged |
| `kernel/`, `firmware/`, `include/`, `tools/`, `etc/`, `usr/`, `var/`, `docs/` | unchanged |

Then `user/` and `lib/rust/` are gone.

**Servers and daemons.** `servers/` holds the microkernel servers that hold calls: fsd, ipd, netd, diskd, consd, piped, init. Ordinary programs that run in the background (httpd, sshd, ntpd, svcd, dhcp, telnetd) stay in `sbin/`. Record this line in `AGENTS.md`, so a new program's home isn't debated.

**Programs on the disk.**
- A program's name on the disk is its directory's name: `bin/ls/main.rs` is `/bin/ls`, and `sbin/sshd/main.rs` is `/sbin/sshd`.
- `tools/fs.py`'s rule "in `/sbin` if its file is in `sbin/`" becomes "if its directory is in `sbin/`".
- A program's modules are the other `.rs` files in its directory and below. The old convention of a module directory named like the file goes away, because the program's directory is that directory.
- Guest test programs keep `tests/NAME.rs` with an optional `tests/NAME/` for modules (#216).

## Global Constraints

- **Byte-identical output.** After the move, `make` produces the same disk image contents (the same programs under the same names), and `make benchmark` gives the same step count, 195,232,197 on main. The kernel and server builds are identical. This is how the move proves it is only a move.
- **The subset baseline keeps every count.**
  - Its paths are rewritten old to new, with the same counts per rule and the same totals.
  - `tools/subset.py`'s scope covers `crates/`, `servers/`, `bin/`, `sbin/`, `kernel/rust` and `tests/*.rs`, plus the module directories.
  - The `EXEMPT` paths and the `tests/` exclusion inside crates follow the move.
  - `uv run python tools/subset.py` exits 0.
- **History follows the move.** Use `git mv`, never delete and re-add, and keep each commit to moves plus path edits, so `git log --follow` and blame keep working.
- **Repository rules.** No em-dashes or double hyphens in prose. Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Never force-push.

## Review Focus

1. **A path missed in a string the tests don't build.** Every tool, test, CI step and current doc that names an old path is updated. A `git grep` for `user/`, `lib/rust/`, `bin/[a-z]*\.rs` and `sbin/[a-z]*\.rs` must find only historical documents and dated CONTEXT entries, listed in the PR. (Task 4.)
2. **A program installed under the wrong name or directory,** for example `/bin/main` or a daemon landing in `/bin`. Diff the image's file list before and after. (Task 3.)
3. **CI caching on dead paths.** The programs cache key hashes `bin/**`, `sbin/**`, `lib/**` and so on. It must hash the new paths, or CI will reuse stale programs. (Task 4.)
4. **`make`'s dependency lists.** The `Makefile`'s `FSD_SOURCES`, `IPD_SOURCES` and `BOOT_SOURCES` must name the new paths, or an edit to a moved file won't trigger a rebuild. Check by touching a moved file and seeing `make` rebuild it. (Task 2.)
5. **Generated files.** `servers/*/xxx-rust.s` must be git-ignored and cleaned by `make clean` and `tools/clean-rust`. (Task 2.)

---

### Task 1: crates

**Files:** `git mv lib/rust/<crate> crates/<crate>` for all seven crates, and `git mv lib/rust/start.s lib/rust-start.s`. Update every `path = "../..."` dependency in the crates' and servers' `Cargo.toml`s and in `tools/rust/tryfs/Cargo.toml`, plus `tools/fs.py`'s library table, `tools/toolchain.py`, `tools/kernel.py`, the `Makefile`, CI's working directories, `tools/subset.py` and the baseline.

- [ ] **Step 1: Record the baseline before moving anything.** Record `make benchmark`'s step count and the disk image's file list (`tools/fs.py ls` or the equivalent). Save both to the scratch directory.
- [ ] **Step 2: Move, and update the paths.**
- [ ] **Step 3: Check it is still the same build.** Run `cargo test` in each moved crate that has host tests, `make` and `make kernel`, `uv run python tools/subset.py` (exit 0, same totals), and the subset tests. Expected: everything passes, and the totals match.
- [ ] **Step 4: Commit:** `layout: lib/rust/* to crates/ (#212)`.

### Task 2: servers and examples

**Files:**
- Moves per the mapping.
- Path edits: `tools/server.py` (sources, the default output path, the include notes), `tools/fs.py`, the `Makefile` (`FSD_RUST`, `IPD_RUST`, `*_SOURCES`, `BOOT_SOURCES`, `clean`), `shell.s` and `demo.s` (`.include`s), the `.include` lines inside `fsd.s`/`ipd.s` for their leaves, `.gitignore` (the generated `*-rust.s`), `tools/clean-rust`, `tools/subset.py` and the baseline, and the tests that name these files (for example `tests/test_fs_find.py`, which assembles `fs_find.s`).

- [ ] **Step 1: Move, and update the paths.**
- [ ] **Step 2: Check Review Focus 4 and 5.** Touch `servers/fsd/fs_find.s` and confirm `make` rebuilds. Confirm `make clean` removes the generated server assembly.
- [ ] **Step 3: Check the build is identical.** `make kernel`, `make`, then `make benchmark`. Expected: the same step count as Step 1 of Task 1. Then run the suite's server tests: `test_fs*`, `test_ip*`, `test_net*`, `test_pipes*`, the console tests and the boot tests.
- [ ] **Step 4: Commit:** `layout: servers/ and examples/ (#212)`.

### Task 3: programs, one directory each

**Files:**
- `git mv bin/<tool>.rs bin/<tool>/main.rs` for each tool, `bin/sh.rs` to `bin/sh/main.rs`, and the same for `sbin/`.
- `tools/fs.py`: program discovery, the install name taken from the directory, the `sbin` rule, and `libraries_used` and the module glob for the new shape.
- `tools/subset.py`'s scope, and its gated-module logic if it assumes `NAME.rs` beside `NAME/`.
- The baseline.
- Tests that build a program by path.

- [ ] **Step 1: Write the failing test first.** It checks that the image's program list after the move equals the list recorded in Task 1 Step 1: the same names, in the same directories (Review Focus 2). It can compare `fs.py`'s listing against a checked-in expected list, or against the recorded one.
- [ ] **Step 2: Move, and update `tools/fs.py`.**
- [ ] **Step 3: Check it is still the same build.** `make`, then `make benchmark`: the same step count. Then the image file list, and the full suite.
- [ ] **Step 4: Commit:** `layout: one directory per program in bin/ and sbin/ (#212)`.

### Task 4: docs, CI, and the sweep

**Files:**
- `.github/workflows/ci.yml`: working directories, cache keys (Review Focus 3).
- `AGENTS.md`: the layout, and the servers and daemons line.
- `README.md`.
- `docs/kernel.md`, `docs/filesystem.md`, `docs/rust-subset.md`, `docs/roadmap.md`.
- `CONTEXT.md`: a new 2026-12-06 entry with the mapping and why now.
- Code comments that cite moved paths.

- [ ] **Step 1: Sweep.** `git grep -n -e 'user/' -e 'lib/rust/' -e 'bin/[a-z_-]*\.rs' -e 'sbin/[a-z_-]*\.rs'`. Fix every hit outside historical documents. List the historical hits left alone in the PR.
- [ ] **Step 2: Run the final gates.**
  - `make clean`, then `make kernel` and `make`;
  - `make benchmark` (the same step count);
  - the full suite;
  - `cargo test` in every crate with host tests;
  - ruff check and format;
  - `uv run python tools/subset.py` (exit 0, the same totals);
  - the image file list unchanged.
- [ ] **Step 3: Commit:** `layout: docs, CI and AGENTS for the layout by role (#212)`.
