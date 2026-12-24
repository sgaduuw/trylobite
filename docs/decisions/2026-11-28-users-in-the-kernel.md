# 2026-11-28 · Users in the kernel

Eelco asked for Unix users and permissions. The first part is the
kernel's: who each process is.

- **Unix's three ids, not one.** Each process has a real, an effective
  and a saved user id and the same for groups, with setresuid's rules
  (`setuid(r, e, s)`, `setgid`), so that a setuid program can drop to
  the user who ran it and come back, and a login program running as
  root can become anyone for good. A single id would have done for
  login alone, and made `passwd` (setuid root) impossible.
- **Supplementary groups, a fixed nine.** In the record, as the
  descriptors are: no allocation in the kernel, and nine is plenty for
  a machine with a handful of users.
- **The kernel checks only kill.** Files are the file server's, so it
  asks the kernel who a caller is (`getcred`, which reads any living
  process, as ps on Unix may) and decides itself; the kernel's own
  rules are Unix's for signals (`KILL_ANY` reaches your own processes,
  or any for root) and root for `setgroups` and a setuid start.
- **Setuid through spawnw.** The file server starts every program file
  for its client with `spawnw`, so a run-as user in its spare `a5` is
  where the setuid bit takes effect, with no window in which the child
  runs as the wrong user, since the call holds the kernel lock until
  the child is set up. Only a root caller may pass one.
- **Root by default.** Init's record starts zeroed, so it and all it
  starts are root, and the shell on the console stays a root shell, as
  before: tests need no login. Names live in /etc/passwd and
  /etc/group, which the kernel never reads, and `ps` shows a number
  where there is no name.
