# 2026-12-01 · svcd: daemons as their own users

Daemons that need no right of root's run as users of their own (`_dhcp`,
`_httpd`), so that a fault in one cannot touch another's files or
processes. They moved out of `/etc/init` into `/etc/svc.d`, a file
each, which `sbin/svcd`, a Rust supervisor that `/etc/init` starts,
reads (docs/kernel.md, Services). init stays assembly and keeps the
servers it needs; supervising daemons with settings of their own is a
program's job, easier in Rust, and later answers `svctl`.

- **ntpd stays in `/etc/init`, as root.** `stepclock` is for init's
  children only. Letting `_ntpd` set the clock would have meant giving
  the kernel a group number to trust; Eelco chose to leave ntpd where it
  is, as root, until the clock right is settled otherwise.
- **`svc.` keys are svcd's, the rest the service's.** The prefix keeps
  a daemon's own `user` or `cmd` from colliding with svcd's, and an
  unknown `svc.` key is said and left out, so a newer key breaks no
  older file. Service keys become its environment with `PATH` and
  `HOME`, and nothing of svcd's own: a service sees what its file says.
- **svcd lends only its supplementary groups.** There is no `exec`: a
  child takes its parent's ids, so svcd sets its environment and
  supplementary groups to the service's, has the file server start the
  program with the service's user and group ids, real ones included
  (`FS_SPAWNAS`), and puts its own back, which its effective id, root
  throughout, allows. Its user and group ids never change, so there is
  no moment in which a service may signal it. A service so has all its
  ids its user's and cannot become root.
- **A service file is root's, in its user's group, mode 640 or less.**
  It says what root starts, so nobody else may change it, and others
  may not read it, since a later `secrets=` key will name a file of the
  same mode. A file that is not so is said and skipped, not fatal. Its
  owner and mode are checked before it is read, and nothing it says is
  repeated on the console until its group has passed too (review,
  2026-12-01): a file someone else could write must not get its words
  onto root's console.
- **The disk tool reads `/etc/passwd` as trystd does** (tools/fs.py
  `text_lines`, `_id`): lines split at \n only, ids as Rust's u32 reads
  them, a line whose ids do not read skipped. `make` and svcd then agree
  on a service's group even for an odd file.
- **Service users have a home that is not there.** Root's home is `/`,
  so a service user with home `/` would let root's
  `/.ssh/authorized_keys` sign in as it through sshd. `/var/empty` does
  not exist, and their shell is `/sbin/nologin`, as on BSD.
- **init ends a program with its process group.** It killed a program
  by its pid, which `svcd` cannot catch, and the kernel lets orphans run
  on: svcd's services survived it, so the machine did not power off
  cleanly at the shell's exit, and a restarted svcd started every
  service twice. Each program line now leads a group, and init ends the
  group (`killpg` with `KILL_ANY`, since by then the services may be
  orphans) at shutdown, when a server it needs ends, and when the
  program ends, before reaping it, while its zombie still holds the
  group's number. A process that makes a group of its own, as an
  interactive shell does, escapes that; ending a remote session's group
  belongs with the remote logins.
- **svcd's boot, measured** (2026-12-02, again after #148). On format 4
  a scripted session that ended under detrytus' default 10 million steps
  no longer did. Method: exact instruction counts from detrytus
  `--stats`, one hart, the init test's disk (the repository's
  `/etc/init` and `/etc/svc.d`), the shell asleep until svcd was done
  (idle costs nothing: 6 s of sleep against 1 s, 5,889 steps), and a
  scratch copy of svcd that exits after a chosen stage, each figure the
  difference from the stage before:

  | | steps |
  |---|---|
  | init spawning svcd (any program: 432,444, `/bin/echo`) | 507,043 |
  | listing `/etc/svc.d` (4 names) | 266,828 |
  | a stat of each file | 359,410 |
  | reading each file, the first time | 1,095,706 |
  | (reading each again: 401,520) | |
  | `/etc/passwd` and `/etc/group`, read once | 623,052 |
  | parsing, `String` and `Vec` | about 102,000 |
  | all of loading | 2,446,933 |
  | starting dhcp and sshd through `FS_SPAWNAS` | 1,569,438 |

  The start costs what init's own start of the same two does (1,592,215),
  so the cost is in svcd's file operations: a first read about 274,000
  steps, a later read of the same file about 100,000, a stat about
  90,000. The difference is the relatime access-time commit of a first
  read, which the filesystem work measured at about 204,000 steps.
  Since #148 (P1) no access time is written when the clock is not past
  the file's modification and change times, but under the test harness
  the clock is past them (the disk is written before the machine boots),
  so every first read still commits and svcd's boot cost the same after
  #148 as before. Before svcd read `/etc/passwd` and `/etc/group` once
  per load they were read for each service, 8 reads, 1,246,000 steps;
  a full boot is now 8,605,347 steps. The rest is the price of a
  directory of service files, accepted: the tests and AGENTS.md's
  example that boot it name a measured budget (tests/test_init.py,
  `SESSION_STEPS`). CI's loopback ping step waits for svcd before
  pinging: read once, svcd started dhcp and sshd inside the ping's
  window on one hart and both pings went unanswered (four runs of four,
  against none with the svcd before; the host clock times a ping, so
  this is load-dependent too). The first ping is lost whenever dhcp and
  sshd run, as on main, so the step checks the second. Making svcd's
  start cheaper would mean fewer files, which is the spec's design.
- **svcd's size.** Its program file is 35,361 trytes (2026-12-02, the length
  of `tools/fs.py`'s `built` for it, reading /etc/passwd and /etc/group
  once; 34,845 before that, 35,242 while it switched its own ids): reading `/etc/passwd`,
  `/etc/group` and each service file with trystd's `String` and `Vec`
  costs what it costs, but it has no `core::fmt`, and its directory is
  put in order as it is read, which saved some 6,000 trytes of the
  library's sort.
