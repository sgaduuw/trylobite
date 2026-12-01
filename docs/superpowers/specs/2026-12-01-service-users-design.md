# Services as their own users: design

## Intent

Each daemon that needs no special right runs as a user of its own
(`_dhcp`, `_httpd`), not as root, so that a fault in one cannot touch
another's files or processes. The servers init needs (console, disk,
files, pipes, network) stay as they are. Daemons move out of
`/etc/init` into one file each under `/etc/svc.d`, which carries how
they start and their own settings. A Rust supervisor, `svcd`, reads
that directory, starts and restarts them, and later answers `svctl`,
a management tool borrowing rcctl's ideas but not its name.

Settled with Eelco, 2026-12-01.

## What exists (main at 8920d28)

- `user/init.s` (assembly) starts the bootstrap rows (consd, diskd,
  fsd) first and unconditionally, since it needs them to read
  `/etc/init`. Then the servers `/etc/init` names (`pipe`, `net`, `ip`),
  in `init_rows` order, then program lines (a path and words, through
  the file server's `FS_SPAWN`), then the shell or `login`.
- A program that exits is done; one that faults or is killed starts
  again, up to `INIT_RETRIES`. A server that ends takes down and
  restarts what needs it.
- Everything init starts runs as root. `spawnw` takes a user id in `a5`
  (root callers only); `FS_SPAWN` passes none, so a program runs as its
  caller unless the file is setuid.
- A new process starts with its parent's user ids, group ids and
  supplementary groups (docs/kernel.md, Users). There is no `exec`.
- `environ(address)` sets the environment every later child copies
  (docs/kernel.md, The environment).
- Signals with `KILL_ANY` already refuse other users' processes; no
  change needed.
- ipd and netd check nothing about the caller: any user may set
  addresses or listen on any port. So dhcp and httpd can run
  unprivileged today. (That openness is a gap of its own; see Left out.)
- `stepclock` is limited to init's children.

## Depends on

- **PR 8 (umask)** and **PR 9 (setgid)** from the filesystem robustness
  effort, for a shared group-writable webroot. Assume both land; do not
  duplicate them. This design does not need PR 9's spawn-with-group:
  `svcd` sets its own group ids before each spawn instead (below).

## The design

### init and `/etc/init`: one change, process groups

- `/etc/init` keeps its server names, `login`, and program lines, which
  init starts as root and supervises as now.
- `init.s` changes in one way (found in planning, settled with the
  coordinator, 2026-12-01): each program line runs in a process group of
  its own, and init ends a program with that group (`killpg`, with
  `KILL_ANY` so orphans in it are reached), at shutdown, when a server
  it needs ends, and when the program ends, before reaping or
  restarting it. Why: init ended a program by SIGKILL to its pid alone,
  which `svcd` cannot catch, and the kernel lets orphans run on, so
  `svcd`'s services outlived it: the machine did not power off cleanly
  at the shell's exit, and a restarted `svcd` started a second copy of
  each service. Services join `svcd`'s group by default, so they go
  with it.
- A process under `svcd` that makes a group of its own (a shell doing
  job control in an sshd session) is not ended with it; docs/kernel.md,
  Services, says what happens to one. Not fixed here.
- Program lines are for the few programs that need what only init's
  children have. Today that is `ntpd`, which `stepclock` requires to be
  init's child (Eelco, 2026-12-01: ntpd stays here, as root, rather
  than give the kernel a group number to trust).
- `/sbin/svcd` is one of those program lines. Init restarts it if it
  faults; it should never exit on its own.

### `svcd`: the supervisor (`sbin/svcd.rs`, Rust, runs as root)

- On start, lists `/etc/svc.d` and starts every entry not disabled, in
  `svc.after` order and otherwise name order.
- For each service, before spawning: sets its own environment
  (`environ`) to the one built for the service, sets its own group ids
  (`setgid`, all three) and supplementary groups (`setgroups`) to the
  service user's, and its own real user id to the service user's, then
  spawns through `FS_SPAWNAS` with the service's user id (below), then
  restores its own environment, real user id and groups. Being
  root (effective user 0 throughout), it may change its groups back.
- Supervises: a service that exits is done; one that faults or is
  killed restarts, up to a retry limit, then `svcd` gives up on it and
  says so on the console. A bad entry is said and skipped; it never
  stops the others.
- Its state per service (process, state, restarts, last exit) is kept
  so `svctl` can read it later; the control channel itself is a later
  PR.

### `FS_SPAWNAS`: spawn with a user id

- The file server gains a spawn that takes a user id to run the child
  as, which only a root caller may give (`E_PERM` otherwise), passed to
  the kernel's `spawnas` record. `KEEP_ID` keeps today's behaviour; a setuid file
  still runs as its owner whatever id is given, as a Unix exec after
  `setuid` would.
- As built (planning, 2026-12-01): `FS_SPAWN` has no word left (a call
  carries the operation and three words, and `spawnf(path, args, n)`
  uses them all), so it is a new operation, `FS_SPAWNAS = 19` (after
  `FS_UMASK = 18`, which merged first), `spawnas(path, how)`, whose
  `how` is a three-word record in the caller's memory (`SA_ARGS`,
  `SA_N`, `SA_UID`), read as `utimes` reads its times. `FS_SPAWN` is
  unchanged, and `FS_PROTOCOL` stays 5, since adding an operation does
  not move it (CONTEXT.md).
- That run-as sets the effective and saved user ids, not the real
  one, so `svcd` sets its own real id to the service user's before the
  spawn and back after (below); otherwise a service could `setuid` back
  to root.
- trystd has it as `process::spawn_file_as(path, args, uid)`.
- docs/filesystem.md has its row.

### `/etc/svc.d/<name>`: one service per file

- The file name is the service name. An empty file is a valid entry.
- Lines are `key=value`. Empty lines and lines starting with `#` say
  nothing.
- `svc.<key>` lines are `svcd`'s; every other key is the service's own
  setting. The prefix keeps the two apart so a daemon's own `user` or
  `cmd` never collides, and `svcd` can add keys later.
- `svcd`'s keys:
  - `svc.cmd`: the program and its arguments, split at spaces, no
    shell. Default: the file name, looked up in `/sbin` then `/bin`
    (fixed, not the service's `PATH`). An absolute path skips the
    lookup.
  - `svc.user`: default `_<name>`, from `/etc/passwd`; its group and
    supplementary groups from the passwd entry and `/etc/group`.
    `root` is allowed, for daemons that switch users (sshd, telnetd).
  - `svc.after`: names of other services to start first. A cycle is
    an error said at load, not a hang.
  - `svc.disabled=1`: keep the entry, start nothing.
  - Unknown `svc.` keys: said, ignored, so adding one breaks no file.
- Service keys become the service's environment, `key=value` as
  written, plus a fixed base (`PATH`, `HOME` from passwd). Nothing of
  `svcd`'s own environment and no `svc.` key reaches it.
- File mode: owned by root, group the service's, not readable by
  others, writable by root only. `svcd` refuses (says, skips) an entry
  that is not. Secrets, if needed later, go in a file a `secrets=` key
  names, same mode.
- A service stays in the foreground; its standard output and error go
  to the console, as init's programs' do.

### Service users

- `/etc/passwd`, `/etc/group` and `/etc/shadow` gain `_dhcp`, `_httpd`,
  one user and one group each, a shell that refuses logins, password
  locked. `_ntpd` waits until ntpd can leave init.
- sshd and telnetd stay root (`svc.user=root`): they switch to the user
  who logs in.

### Migration (the repository's `etc/`)

- `etc/init`: keeps `pipe`, `net`, `ip`, `/sbin/ntpd`, gains
  `/sbin/svcd`; loses dhcp, sshd, and the commented telnetd and httpd.
- `etc/svc.d/dhcp` (`svc.cmd=dhcp -d`), `etc/svc.d/sshd`
  (`svc.user=root`), `etc/svc.d/telnetd` and `etc/svc.d/httpd` with
  `svc.disabled=1` (both off today).
- `make` and `tools/fs.py` put `etc/svc.d` on the disk with those
  modes and groups.

### `svctl` (later PR)

Verbs after rcctl: `enable`, `disable`, `start`, `stop`, `restart`,
`check`, `reload`, `get`, `set`, `ls all|on|off|started|stopped|failed|
rogue`. Enabled means the file exists and is not disabled. Packages
ship disabled defaults in a system directory (for example
`/usr/share/svc/`); `enable` copies one into `/etc/svc.d`, after which
it is the admin's. No `order` verb. Programs in `/etc/init` are shown
but refused. Talks to `svcd` over a control channel added in that PR.

## Left out

- **Network privilege.** ipd and netd accept any caller. Who may set
  addresses or listen below 1024 is a separate decision.
- **ntpd as `_ntpd`**, until the clock right is settled otherwise.
- Restart policies beyond the default, resource limits.

## Delivery

1. `FS_SPAWN` with a user id, in fsd, trystd and docs, with tests.
2. `svcd`, the `/etc/svc.d` format, service users, and moving the
   repository's daemons, with tests.
3. The control channel and `svctl`.
