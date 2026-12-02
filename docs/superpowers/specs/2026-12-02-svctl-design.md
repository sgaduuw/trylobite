# svctl and svcd's control channel: design

## Intent

Step 3 of `2026-12-01-service-users-design.md`. An admin manages the
daemons of `/etc/svc.d` from the shell with `svctl`, a tool borrowing
OpenBSD rcctl's verbs but not its name, instead of editing files and
rebooting. `svcd` already keeps each service's state for this; it
answers every call with `E_INVAL` today.

Settled with Eelco, 2026-12-02.

## Goals

- The verbs of the service-users spec: `enable`, `disable`, `start`,
  `stop`, `restart`, `check`, `reload`, `get`, `set`,
  `ls all|on|off|started|stopped|failed|rogue`.
- Anyone may look (`ls`, `check`); every other verb is root's.
- `svcd` stays small. Its boot cost was measured and accepted on
  2026-12-02 (CONTEXT.md, svcd); this change should add as little to it
  as it can, and the growth is measured and written down.

## Non-goals

- Restart policies beyond the existing default, resource limits, an
  `order` verb (service-users spec, Left out).
- Managing `/etc/init`'s programs. They are shown, but refused.
- A `svctl` that works as a non-root user for changes (no setuid
  `svctl`): root logs in to manage services.

## Anti-goals

- `svcd` writing files. Every file change is `svctl`'s, as root, under
  the existing file permissions.
- Status through files or signals alone: signals carry no data, and a
  status file would commit to disk on every change.
- Leaking service settings to users: `get` is root's, since a service
  file is mode 640 and may hold secrets.

## Approaches

1. **`svctl` edits the files, `svcd` runs the services (chosen).** File
   verbs (`enable`, `disable`, `set`, `get`) are `svctl` alone, acting on
   `/etc/svc.d` as root, then asking `svcd` to read the directory again.
   `svcd` gains only runtime operations. Keeps `svcd` small; file
   permissions already enforce root for edits. Cost: two programs know
   the service file format, so its parser is shared.
2. **`svcd` does everything, `svctl` only passes calls.** One owner of
   the files and the format, but `svcd` grows by file writing, copying
   and key editing that the root process pages in at every boot for a
   tool run rarely, and a bad call can do more to root. Rejected: keep
   `svcd` small.
3. **No server name; `svcd` writes status to a file, `svctl` signals
   it.** Rejected: signals carry no data, and every state change would
   cost a disk commit.

## The design

### The channel

- `svcd` registers the server name `svc`, with a protocol version
  `SVC_PROTOCOL` defined in `include/layout.s` beside the others and
  mirrored in trystd's `sys`. This takes the 8th of the kernel's 9 names
  (console, disk, fs, pipe, net, ip, ntp hold the other seven); write
  that down where the names are listed, so the last one is spent
  knowingly.
- A call is the usual four words: an operation and three arguments.
  A service name travels as the file server's paths do: a pointer and a
  length in the caller's memory, read with `copyin`. Status goes back
  with `copyout` into a buffer the caller names.
- `svcd` asks `getcred` for the caller's ids on every call. Status is
  open to anyone; every other operation needs effective user 0, else
  `E_PERM`.
- `svcd` keeps blocking only in `receive`, as now.

### `svcd`'s operations

- **status:** one fixed-size record per service, into the caller's
  buffer: name, state, process id, restarts, last exit. The buffer's
  size bounds how many come back; the reply says how many there are, so
  a caller can see it got them all.
- **start NAME:** starts it and resets its restart count, so a failed
  service can be started by hand. A running one is left alone.
- **stop NAME:** replies once the signal is sent, not when the service
  has ended. SIGTERM, then SIGKILL if it is still alive after a
  grace period. The grace period uses `svcd`'s alarm (`NOTE_ALARM`), so
  `svcd` never waits outside `receive`. The service is then **stopped**,
  a new state that is not restarted when it ends. Runtime only: at the
  next boot an enabled service starts again.
- **restart NAME:** stop, then start once it has ended; replies at once.
- svcd holds no call open: one alarm for grace periods, no list of
  waiting callers. A second stop of a service already stopping, or a
  reread while one is, changes nothing about that stop. (My call, to
  keep `svcd` small; builder check, 2026-12-02.)
- **reload NAME:** SIGHUP to the running process. What the daemon does
  with it is its own business, as with rcctl.
- **reread:** loads `/etc/svc.d` again.
  - A new service is added but not started.
  - A changed service's settings apply at its next start.
  - A running service whose file was removed or now says
    `svc.disabled=1` keeps running and is reported **rogue** (rcctl's
    sense: running but not enabled).
  - Running processes are matched to the reloaded services by name.

States: the existing Disabled, Waiting, Running, Done, Failed, plus
Stopped; rogue is reported, derived from Running and not enabled.

### `svctl`

- `enable NAME`: if `/etc/svc.d/NAME` exists, removes its
  `svc.disabled=1`; if not, copies `/usr/share/svc/NAME` there (without
  any `svc.disabled` line). Then reread. Does not start it; `start` does.
- `disable NAME`: sets `svc.disabled=1` in `/etc/svc.d/NAME`, keeping
  the admin's other lines. Then reread. Does not stop it; it shows as
  rogue until stopped.
- `set NAME KEY VALUE` and `get NAME [KEY]`: edit or print the file's
  lines. Then reread, for `set`.
- `start`, `stop`, `restart`, `reload`: the operations above. `stop`
  and `restart` then read status until the service has ended (or, for
  restart, is running again), a bounded number of times past the grace
  period, so `svctl stop x; svctl check x` exits 1. The waiting is
  `svctl`'s, not `svcd`'s; a time-out says so and exits 1.
- `check NAME`: exit 0 if running, 1 if not, as rcctl's.
- `ls WHICH`: from the status records, the files of `/etc/svc.d` and
  `/usr/share/svc` (for `off`: shipped but not enabled), and `/etc/init`'s
  program lines (shown in `all`, marked as init's).
- A name that is one of `/etc/init`'s programs is refused for every
  changing verb, saying it is init's.
- With no `svc` registered: file verbs still work (the reread is
  skipped, said); runtime verbs say `svcd not running` and exit 1.
- Files `svctl` writes in `/etc/svc.d` meet `svcd`'s rule: root's, in
  the service user's group, mode 640 or less. A file `svcd` would refuse
  is never written.

### Shipped services

- The repository keeps one copy of each service file, under
  `usr/share/svc/` (dhcp, httpd, sshd, telnetd), each carrying
  `svc.disabled=1`, as the service-users spec's "disabled defaults".
  `etc/svc.d/` leaves the repository.
- The build puts all four in `/usr/share/svc` and enables dhcp and sshd
  into `/etc/svc.d` the way `svctl enable` would (copied without the
  `svc.disabled` line, with `svcd`'s owner, group and mode), from a list
  in the Makefile. So a built disk starts dhcp and sshd and not telnetd
  or httpd, as now, and `svctl enable telnetd` on a stock disk copies
  from `/usr/share/svc`. (My call, following the service-users spec;
  builder check, 2026-12-02.)
- `ls off` on a fresh disk is therefore httpd and telnetd: shipped, not
  in `/etc/svc.d`. A file in `/etc/svc.d` with `svc.disabled=1`, as
  `disable` leaves it, is off too.
- What moves with it: Makefile and `tools/fs.py services`, the
  `etc/init` comment, docs/kernel.md Services, and `test_init`'s
  assertion that telnetd is not started (still true, now for another
  reason).

### The shared file format

- The `key=value` parser (comments, empty lines, `svc.` keys) moves out
  of `sbin/svcd.rs` into a small crate under `lib/rust/` that both
  programs build against, so the two cannot disagree on what a file
  says.
- `tools/fs.py` is a third reader (its `service_group` for the build).
  It stays Python; a test runs the same sample files through it and
  through the crate and checks they agree on user and disabled.

## Costs to measure and record

- `svcd`'s size in trytes before and after (35,361 on main at ac6ca89),
  and its boot steps on 1 hart with the init test's disk (8,605,347 on
  2026-12-02, CONTEXT.md). If either budget in `tests/test_init.py` or
  the AGENTS.md example loses its margin, say so rather than raising it
  quietly.

## Left to the builder

- Operation numbers, the status record's layout, field widths, and
  `SVC_PROTOCOL`'s value.
- The stop grace period, as a constant with its reason.
- `svctl`'s output format for `ls` and its messages.
- The shared crate's name and exact surface.
- How `make` puts `/usr/share/svc` on the disk (`tools/fs.py` has the
  `services` step for `/etc/svc.d`).
- Tests, per AGENTS.md: at least the permission split (a user's `ls`
  and `check` work, every other verb is refused), stop not restarting,
  start after Failed, reread with an added and a removed service
  (rogue), enable from `/usr/share/svc`, and the refusal of `/etc/init`
  names.
- Docs: `docs/kernel.md` (Services and Names), CONTEXT.md glossary for
  new terms (stopped, rogue, `svc`), and the service-users spec's
  Delivery step 3 pointing here.
