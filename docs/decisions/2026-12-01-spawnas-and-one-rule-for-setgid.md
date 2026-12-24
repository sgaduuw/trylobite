# 2026-12-01 · spawnas, and one rule for setgid

- **`spawnas` as a new call, 65.** `spawnw` already uses all five
  argument registers (window, for, args, n, and the user id in a5), and
  a Rust helper has no sixth. A setgid program needs a group as well.
  Three ways to fit it in lost: packing the two ids into a5 caps both
  at half a word, while `setuid`, `setgid` and `chown` take any
  non-negative word, so a file owned by a larger id could not run as
  its owner; packing `window` and `for` into one register is bounded
  but makes a call nobody can read; and a pending "run the next child
  as" on the caller is hidden state, which a second thread could
  interleave with. So a5 of `spawnas` is the address of an `RA_` record
  in the caller's memory, as `getcred` writes its buffer.
- **`spawnw` is unchanged.** Its a5 stays the user id, so its docs and
  tests stay true. Both calls share `spawn_file`, which checks the
  record and every id in it after the arguments and before anything
  starts, so all of it changes or none. Reading the record is not free of
  effects: it can grow the caller's stack, as `getcred` does, which is
  harmless.
- **`spawnas` names the real ids too**, at the service-users work's
  request. A root supervisor, svcd, starts each daemon as its own user.
  With only effective and saved ids in the record, the child kept real
  id 0 and could setuid back to root; the workaround, svcd setting its
  own real id to the daemon's around each spawn, opened a window in
  which the daemon could SIGKILL svcd, since the signal rule matches the
  target's real and saved ids, and a review reproduced it. With
  `RA_RUID` and `RA_RGID` the kernel sets the child's real ids and
  svcd's never change, so the window is gone. All four fields share one
  check, before anything starts. No supplementary-group field: the
  signal rule matches user ids only, so a supervisor calling setgroups
  on itself opens no window. For `FS_SPAWN` the file server writes
  `KEEP_ID` there, so setuid and setgid programs keep their caller's
  real ids, as on Unix; `FS_SPAWNAS` passes on the real ids its root
  caller names ([FS_SPAWNAS: the ids for a program
  file](2026-12-01-fs-spawnas-the-ids-for-a-program-file.md)).
- **The server always uses `spawnas`.** Each id is `KEEP_ID` for a bit
  that is clear, so one call serves every program file. The ids sit in
  a word-aligned buffer the server keeps for the purpose, since the
  buffer every stat and node sum fills could be overwritten between
  filling it and the call.
- **One predicate for creation and for `chmod`.** `Who::keeps_setgid`
  decides both whether a new file keeps a setgid bit it asked for and
  whether `chmod` leaves one: root, a caller in the file's group, or a
  directory. Two copies of that rule would drift, and the gap would be a
  way to get a program that runs in a group its maker is not in (make it
  in another group's setgid directory, or chmod the bit onto a file
  given to a group the owner is outside).
- **Directories keep the bit by design.** A setgid directory only
  passes its group to what is made in it, so keeping it gives no one a
  group they are not in. Linux clears it on `chmod` by a non-member as
  well; here it is kept, so a directory made in a setgid one stays setgid
  whatever its maker's groups. A setgid file with no group x bit is not
  special-cased: the x check is the caller's, as for any program.
- **A write by anyone but root clears setuid and setgid**, Linux's rule,
  decided 2026-12-01. A setuid or setgid program that someone other than
  root may write is an escalation waiting for a mistake: they replace its
  contents, the bit stays, and their code runs as the file's owner or
  group. It only matters once a wrong `chmod` or a group-writable
  program already exists, so it is defence in depth. The test is the
  caller's effective uid not being 0, taken from the call being served
  (`Who`), not from whoever opened the descriptor or called last: a
  descriptor a child inherits is written by the child, and a process
  that drops root after opening writes as the user it now is. That
  needs `serve` to refresh `Who` for `IO_WRITE` too; it did not at
  first, and a write then saw whoever made the last file call. `write`
  clears the bits in the inode it already rewrites for the size and
  times (no extra commit work), and `open` with `O_TRUNC` on a non-empty
  file does the same (an empty one cannot run, and any later non-root
  write clears the bits); root keeps them, since `install` may rewrite
  a setuid program on purpose. Linux also keeps setgid on a file whose
  group has no execute bit, because that combination means mandatory
  locking; trylobite has none, so it clears the bit regardless.
  Contents change in no other way: `rename` and `unlink` move names,
  `spawnf` reads, and the host's disk tool is a tool of the person who
  owns the disk image.
