# 2026-12-13 · Orphaned groups read E_IO (#180)

A background reader whose process group is orphaned was sent `SIGTTIN`
and, keeping the default action, stopped for good: nobody was left to
send `SIGCONT`. Unix answers such a read `EIO` and sends nothing; consd
now does the same.

- **Orphaned, without sessions.** POSIX: no member has a parent in a
  different group of the same session. trylobite has no sessions, so
  any living parent outside the group counts. A parent that ended
  counts for nothing: `bury` leaves its children `NO_PARENT` and does
  not hand them to init, so a group whose outside parents have all
  ended is orphaned. Init's group is, by this rule, but consd never
  judges init's group's reads.
- **A call of its own, `orphaned(pgrp)` (68),** not a word of `proc`'s.
  It was first a `PI_ORPHAN` word, but working it out scans the process
  table, and `proc` is called for every process by `ps` and `top`
  (quadratic), and in tight loops by tests that time a race to the tick:
  `test_busy_signals` went `LATE` on three harts. Now only consd pays,
  on a background read. Worked out when asked, not kept up to date in
  each record. `E_NOPROC` for an empty group, `E_INVAL` out of range.
  Its entry in `CALLS` is a closure over `done`, so that no new
  `-> i32` adds to the `int-binary` baseline (docs/rust-subset.md).
- **Decided before sending, like the rest.** Asked at the read, the
  answer can go stale before the reply (a parent ending just after), as
  `PI_SIGIGN` can; the kernel's own rule still catches that case, since
  a stopped process that loses its parent is sent `SIGHUP` and
  `SIGCONT` (`jobs::orphaned`).

**Tests.** `test_orphaned_refuses_a_group_out_of_range_and_names_an_empty_one`, and
`test_a_background_reader_in_an_orphaned_group_gets_e_io_and_is_not_stopped`,
on one hart and three: `orphaned` says 0 while the reader's parent
lives and 1 after, and the read is answered `E_IO` with the reader
running on. Before the consd change the reader stopped and the machine
deadlocked.
