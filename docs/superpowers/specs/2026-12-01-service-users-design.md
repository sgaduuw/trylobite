# Services as their own users: design

## Intent

Each daemon runs as a user of its own (`_dhcp`, `_httpd`), not as root,
so that a fault in one cannot touch another's files or processes. The
servers init needs (console, disk, files, pipes, network) stay as they
are. Daemons move out of `/etc/init` into one file each under
`/etc/svc.d`, which carries how init starts the daemon and the daemon's
own settings. A later tool, `svctl`, manages them, borrowing rcctl's
ideas but not its name.

Settled with Eelco, 2026-12-01.

## What exists (main at 8920d28)

- `user/init.s` starts the bootstrap rows (consd, diskd, fsd) first and
  unconditionally, since it needs them to read `/etc/init`. Then the
  servers `/etc/init` names (`pipe`, `net`, `ip`), in `init_rows` order,
  then program lines (a path and words), then the shell or `login`.
- A program that exits is done; one that faults or is killed starts
  again, up to `INIT_RETRIES`. A server that ends takes down and
  restarts what needs it.
- Everything init starts runs as root. `spawnw` takes a user id in `a5`
  (root callers only); there is no group argument (PR 9 adds one).
- `environ(address)` sets the environment every later child copies
  (docs/kernel.md, The environment).
- Signals with `KILL_ANY` already refuse other users' processes; no
  change needed.
- ipd and netd check nothing about the caller: any user may set
  addresses or listen on any port. So dhcp, sshd and httpd can run
  unprivileged today. (That openness is a gap of its own; see Left out.)
- `stepclock` is limited to init's children, not to root, so ntpd keeps
  working as `_ntpd`.

## Depends on

- **PR 8 (umask)** and **PR 9 (setgid)** from the filesystem robustness
  effort. Assume both land; do not duplicate them. PR 9's kernel change
  for spawning with a group is what lets init start a service with its
  group as well as its user.

## The design

### `/etc/init`: the critical set

- Keeps the server names and `login`. Program lines move out (below).
- consd, diskd and fsd stay hard-coded, started before the file is
  read; they run as root, as now.
- A file that cannot be parsed: init says so on the console and starts
  only the bootstrap rows and the shell, not a guess.
- Critical servers keep today's policy: an ending server restarts with
  everything that needs it.

### `/etc/svc.d/<name>`: one daemon per file

- The file name is the service name. An empty file is a valid entry.
- Lines are `key=value`. Empty lines and lines starting with `#` say
  nothing.
- `svc.<key>` lines are init's; every other key is the service's own
  setting. The prefix keeps the two apart so a daemon's own `user` or
  `cmd` never collides with init's, and init can add keys later.
- Init's keys:
  - `svc.cmd`: the program and its arguments, split at spaces, no shell.
    Default: the file name, looked up in `/sbin` then `/bin` (fixed, not
    the service's `PATH`). An absolute path skips the lookup.
  - `svc.user`: default `_<name>`, looked up in `/etc/passwd`. Its group
    is the passwd entry's group.
  - `svc.after`: names of other services or critical servers to start
    first. A critical server may never wait on a service; a load-time
    error, not a hang.
  - `svc.restart`, `svc.reload`, `svc.disabled`: reserved for the
    builder or a later PR; keep the parser accepting unknown `svc.`
    keys with a warning so adding one breaks no file.
- Service keys become the service's environment, `key=value` as
  written. Init builds each service's environment only from that file
  plus a fixed base (`PATH`, `HOME` from passwd); nothing from init's
  own environment and no `svc.` key reaches it.
- File mode `root:_<name> 0640`. Init refuses (says, skips) a file
  that others can read or anyone but root can write. Secrets, if
  needed later, go in a file a `secrets=` key names, same mode.
- A service must stay in the foreground; its standard output and error
  go to the console, as program lines' do now.
- Started after every critical server is up, in `svc.after` order and
  otherwise name order. A service that exits is done; one that faults
  or is killed restarts up to `INIT_RETRIES`, then init gives up on it
  and boot continues. A bad file is said and skipped.
- Shutdown: services end before critical servers.

### Service users

- `/etc/passwd` and `/etc/group` gain `_dhcp`, `_ntpd`, `_sshd`,
  `_telnetd`, `_httpd`: one user and one group each, shell
  `/bin/false` or equivalent, password locked in `/etc/shadow`.
- sshd may need to read users' `authorized_keys` and switch to the
  user who logs in. If it cannot as `_sshd`, it stays root for now and
  the gap is written down, not papered over.

### Migration

- The repository's `/etc/init` moves `dhcp -d`, `ntpd`, `sshd` (and the
  commented telnetd, httpd) to `etc/svc.d/` files. `dhcp -d` becomes
  `svc.cmd=dhcp -d`, or dhcp reads a setting; the builder's call.
- Program lines left in an old `/etc/init`: either still accepted, as
  root, with a warning, or refused. Builder's call; document it.

### `svctl` (later PR)

Verbs after rcctl: `enable`, `disable`, `start`, `stop`, `restart`,
`check`, `reload`, `get`, `set`, `ls all|on|off|started|stopped|failed|
rogue`. Enabled means the file exists. Packages ship disabled defaults
in a system directory (for example `/usr/share/svc/`); `enable` copies
one into `/etc/svc.d`, after which it is the admin's. No `order` verb:
order is `svc.after` plus the two phases. Critical servers are shown
but `enable`, `disable` and `stop` refuse them. Needs init to keep
per-service state (process, state, restarts, last exit) and a control
channel; build those in the PR that needs them, not before.

## Left out

- **Network privilege.** ipd and netd accept any caller. Who may set
  addresses or listen below 1024 is a separate decision.
- `svc.restart` policies beyond today's, resource limits, reserved
  process slots.

## Delivery

1. Service users in passwd/group/shadow; init starts program lines as
   a user (needs a way to pass a user id through the file server's
   spawn; PR 9 for the group).
2. `/etc/svc.d` loading, key parsing, the per-service environment and
   file-mode checks; move the repository's daemons there.
3. Per-service state and the control channel, then `svctl`.
