# Services as their own users Implementation Plan (delivery steps 1 and 2)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let a root process start a program file as another user (step 1), then use that in `svcd`, a supervisor that starts the daemons of `/etc/svc.d` each as its own user, with its own environment, and restarts the ones that fault (step 2).

**Architecture:** The file server gains one operation, `FS_SPAWNAS(path, how)`, whose `how` is a three-word record in the caller's memory (arguments, their length, the user id), because `FS_SPAWN` already uses all three words a call carries. The server checks the caller is root and passes the id to `spawnw`'s `a5`, which sets the child's effective and saved user ids. `svcd` (`sbin/svcd.rs`, Rust, run as root from `/etc/init`) reads `/etc/svc.d`, and for each service sets its own environment, group ids, supplementary groups and **real** user id to the service's, spawns with `FS_SPAWNAS`, and puts its own back. It waits in `receive` for its children's `NOTE_ENDED`, restarts a service that faulted or was killed up to `SVC_RETRIES` times, and keeps each service's state for a later `svctl`.

**Tech Stack:** Rust (file server `user/rust/fsd`, trystd, `sbin/svcd.rs`), detrytus assembly for the tests' programs, Python (`tools/fs.py`, pytest).

**Spec:** `docs/superpowers/specs/2026-12-01-service-users-design.md` (Delivery items 1 and 2).

**One branch**, `feature/service-users` off `main`, one commit or more per step. Not pushed; the owner opens the pull request.

## What planning found in the code

Three facts the spec did not account for, each settled with the coordinator before code (2026-12-01):

1. **`FS_SPAWN` has no free word.** `SYS_CALL` carries the operation and three words, and `spawnf(path, args, n)` uses all three. Rejected: packing `n` and the id into one word (limits ids, and PR 9's plan rejected the same packing for `spawnas`); changing `FS_SPAWN` itself to take a record (every caller changes: init.s twice, trystd twice, tests). Chosen: a new operation, `FS_SPAWNAS = 18` (19 as merged, after `FS_UMASK`), record `{SA_ARGS, SA_N, SA_UID}` read with `SYS_COPYIN` as `utimes` reads its times. `FS_SPAWN` stays as it is and means `KEEP_ID`. `FS_PROTOCOL` stays 4: CONTEXT.md records that adding an operation does not move it (FS_STATFS, FS_RENAME), since no older client sends it. **Collision:** PR 8 (umask, not on this branch) also takes operation 18 (`FS_UMASK`) and moves `FS_NOPS` to 19; whichever merges second renumbers. PR 9 rewrites `Server::spawn` to call `spawnas` with a record of its own: expect a conflict there, not duplicated work.
2. **`spawnw`'s run-as leaves the real user id alone** (`cred::run_as` sets effective and saved). A service started with only that would have real id 0 and could `setuid` back to root (`set_ids` lets anyone take one of its three ids). `svcd` therefore also sets its own real user id to the service's before the spawn (its effective id stays 0, so it can put it back), as the spec has it do for its group ids. Test: the service's `getcred` shows all three ids as its user's, and `setuid(0)` fails.
3. **A setuid file still runs as its owner** when an id is given, as a Unix exec after `setuid` would. Documented in docs/filesystem.md.

A fourth: init ended a program by SIGKILL to its pid alone, so `svcd`'s services would outlive it. init now ends a program line with its process group (Task 7); the spec's init section says so.

## Global Constraints

- Every shared number goes in `include/layout.s` (`FS_SPAWNAS`, `SA_*`, `SPAWNAS`); never a literal in the server, trystd or a test. `svcd`'s own constants (`SVC_RETRIES`, the paths) are its own.
- Failures are negative and named (`E_PERM`, `E_INVAL`, `E_FAULT`); `KEEP_ID` (-1) is an id, not a failure.
- No em dashes or double hyphens in prose. Comments say why.
- Each gate by its own exit status, run alone, never through a pipe: `uv run ruff check tests tools`, `uv run ruff format --check tests tools`, `make kernel`, the touched test files, then `uv run pytest -n auto --dist worksteal`.
- The file server's image is `FS_PAGES` pages and its stack about 9,800 trytes; `tools/server.py` refuses more. Keep op methods `#[inline(never)]`.
- `svcd` stays small: no `core::fmt` (`io::Line` for messages, an exit code from `run`), as the small tools do.
- Each behaviour test is seen to fail: break the guarded code, run, see red for the intended reason, restore.

## Review Focus

1. **A non-root caller naming a user.** `FS_SPAWNAS` with any id but `KEEP_ID` from a caller whose effective user is not root is `E_PERM` and starts nothing; `KEEP_ID` from anyone behaves as `FS_SPAWN`. Test: Task 2.
2. **A bad record.** Misaligned, or not all in the caller's memory: `E_FAULT`; a negative id other than `KEEP_ID`: `E_INVAL`; each starts nothing. Test: Task 2.
3. **A service that tries to become root again.** All three user ids are the service user's, so `setuid(0)` fails. Test: Task 8.
4. **A service file another user could change or read.** Wrong owner, group or mode: said and skipped, the others still start. Test: Task 8.
5. **A faulting service.** Restarted `SVC_RETRIES` times, then given up on and said; a service that exits is done. Test: Task 8.

---

## Step 1: `FS_SPAWNAS`

### Task 1: the operation in the file server

**Files:** Modify `include/layout.s`, `user/rust/fsd/src/lib.rs`.

- Produces in `include/layout.s`: `FS_SPAWNAS = 18`, `FS_NOPS = 19` (19 and 20 as merged), `SA_ARGS = 0`, `SA_N = 3`, `SA_UID = 6`, `SPAWNAS = 9` (trytes, from `SA_ARGS - 1`).
- `spawnas(path, how)`: `a3` the path, `a4` a word-aligned record: the arguments' address, their length in trytes, and the user id to run the child as, effective and saved, or `KEEP_ID`. Results as `spawnf`, plus `E_FAULT` (record misaligned or not all there), `E_INVAL` (an id below `KEEP_ID`), `E_PERM` (an id other than `KEEP_ID` from a caller whose effective user is not root). The checks come before the path is looked up.
- In the server: `spawn(args, n, uid)` (was `spawn()`), `FS_SPAWN` calls it with `(a[1], a[2], KEEP_ID)`; `spawnas()` reads the record into `sys::words()`, checks, and calls it. A setuid file runs as its owner whatever the id.

- [ ] Write the failing tests (Task 2), run, see `E_INVAL` (unknown operation) where results are expected.
- [ ] Implement; `make kernel` exit 0.

### Task 2: tests

**Files:** Create `tests/test_files_spawnas.py`, built on `tests/test_files.py`'s helpers (`report`, `disk`, `said`, `string`, `run`, `disk_program`, `wait_for`).

- `test_root_starts_a_program_file_as_another_user`: a disk program exits with `ruid*100 + euid*10 + suid` from `getcred`; started with id 7 it gives 77 (real 0); with `KEEP_ID` 0.
- `test_only_root_names_a_user`: the parent first `setuid(KEEP_ID, 5, KEEP_ID)`; `FS_SPAWNAS` with id 7 is `E_PERM`, with `KEEP_ID` starts the child (as 5).
- `test_a_bad_record_starts_nothing`: misaligned record `E_FAULT`; id -2 `E_INVAL`; then a plain spawn gets the next process number (nothing was started).
- `test_a_setuid_file_runs_as_its_owner_whatever_id_is_given`: file owned by 9, mode 4755, id 7: euid 9.
- Break each guard in turn (the root check, the setuid precedence, the id passed) and see the matching test fail.

### Task 3: trystd

**Files:** Modify `lib/rust/trystd/src/process.rs`; add a use in `tests/rstd.rs` only if it needs one.

- `pub fn spawn_file_as(path: &[u8], args: &[u8], uid: u32) -> io::Result<Child>`: as `spawn_file`, through `FS_SPAWNAS` with a `Words` record; the id is stored as a whole word so no `u32` can alias `KEEP_ID`.

### Task 4: docs

**Files:** `docs/filesystem.md` (call table row for `FS_SPAWNAS`, the `spawnf` permission row), `include/layout.s` comments, the spec's `FS_SPAWN` section (what was built). Commit step 1.

---

## Step 2: `svcd`

### Task 5: service users

**Files:** `etc/passwd`, `etc/group`, `etc/shadow`.

- `_dhcp:x:80:80:dhcp:/var/empty:/sbin/nologin` and `_httpd:x:81:81:httpd:/var/empty:/sbin/nologin`, groups `_dhcp:x:80:` and `_httpd:x:81:`, shadow `_dhcp:*:` and `_httpd:*:` (locked, as `nobody`). Ids 80 and 81: below `nobody`, apart from the tests' users (5 to 9).
- Home `/var/empty`, which does not exist, not `/`: root's home is `/`, so a service user with home `/` would let root's `/.ssh/authorized_keys` sign in as it through sshd.
- `sbin/nologin.rs`, the shell that refuses logins the spec asks for: says `This account is currently not available.` and exits 1, as BSD's nologin.

### Task 6: `/etc/svc.d` on the disk

**Files:** `tools/fs.py`, `Makefile`, `tests/kernel.py` (`bin_disk(services=...)`), `etc/svc.d/{dhcp,sshd,telnetd,httpd}`.

- `tools/fs.py services IMAGE DIR`: each file of DIR goes to `/etc/svc.d/<name>`, owner root, group the service user's primary group read from the **image's own** `/etc/passwd` (`svc.user`, default `_<name>`), mode 0640. One reading of the rule, shared by `make` and the tests.
- `bin_disk(services={name: text})` puts them the same way (implies `users=True`).

### Task 7: init ends a program with its group

**Files:** `user/init.s`, `tests/test_init.py`.

Settled with the coordinator: without it, `svcd`'s services outlive a SIGKILL to `svcd`'s pid, since the kernel lets orphans run on; at shutdown the machine then reports a deadlock or stays on, and a restarted `svcd` starts a second copy of each service. So init starts each program line in a process group of its own (`setpgrp(PGRP_CHILDREN, PGRP_NEW)` around its starts) and ends one with `killpg` on that group, at shutdown, when a server it needs ends, and before restarting one that faulted or was killed. Services join `svcd`'s group by default, so they go with it.

- Edge, documented, not fixed here: a process under `svcd` that leads a group of its own (a shell doing job control under sshd) is not in `svcd`'s group and escapes the `killpg`. docs/kernel.md says what happens to it at shutdown and on an `svcd` restart.
- Tests: `/bin/spin` started by a program line ends at shell exit with a clean power-off (exit 0) when started through a parent that spawns it (`svcd` with a spin service); after `svcd` is killed from the shell, init restarts it and only one copy of the service runs.

### Task 8: `sbin/svcd.rs` and its tests

**Files:** Create `sbin/svcd.rs`, `tests/test_svcd.py`, a test program `tests/whoami-svc.rs` (prints `getcred`'s three user ids, the environment, and whether `setuid(0)` worked).

- Load: list `/etc/svc.d` (missing: nothing to do), each regular file a service. Mode check (owner root, group the service user's, mode & 0o027 == 0), parse (`key=value`, `#` and empty lines say nothing; `svc.cmd`, `svc.user`, `svc.after`, `svc.disabled`; unknown `svc.` keys said and ignored; other keys the environment), user and groups from `/etc/passwd` and `/etc/group`, `PATH=/bin:/sbin` and `HOME` added. Order: `svc.after`, else name order; a cycle said, its members not started.
- Start one: environment, `setgroups`, `setresgid(g, g, g)`, `setresuid(uid, -, -)`, `spawn_file_as(path, args, uid)` (`/sbin/NAME` then `/bin/NAME` for a bare name), then put back root's real id, groups, group ids and an empty environment. Said: `svcd: started dhcp, process 9`.
- Supervise: `receive`; `NOTE_ENDED` for a child: `wait`; exited: done (`svcd: dhcp exited with code 0`); faulted or killed: start again (`svcd: dhcp ended, starting it again`) up to `SVC_RETRIES` (3), then `svcd: dhcp ended too often, giving up on it`. A call: `E_INVAL` (the control channel is step 3).
- Tests (`shell.s`, `bin_disk(etc_init="/sbin/svcd\n", services=...)`): a service runs as its user (all three ids) and cannot become root; it sees only its own keys plus `PATH` and `HOME`, not another service's nor `svc.` keys; an entry with mode 0644 is skipped and said while the next starts; `/bin/crash` as a service is started 4 times and given up on; a disabled entry starts nothing.

### Task 9: migration and docs

**Files:** `etc/init`, `etc/svc.d/*`, `tests/test_init.py` (the repository `etc/init` tests), `docs/kernel.md` (The shell, `/bin` and `/sbin`, a section for `svcd`), `CONTEXT.md` (svcd and ntpd), README only if what it shows stops being true.

- `etc/init`: `pipe`, `net`, `ip`, `/sbin/ntpd`, `/sbin/svcd`; dhcp, sshd and the commented telnetd and httpd go to `etc/svc.d` (`dhcp`: `svc.cmd=dhcp -d`; `sshd`: `svc.user=root`; `telnetd`: `svc.user=root`, `svc.disabled=1`; `httpd`: `svc.disabled=1`).
- Full gate, commit step 2.
