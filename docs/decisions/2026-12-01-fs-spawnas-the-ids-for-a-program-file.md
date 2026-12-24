# 2026-12-01 · FS_SPAWNAS: the ids for a program file

`svcd` (docs/superpowers/specs/2026-12-01-service-users-design.md)
starts each daemon wholly as its own user, so the file server's spawn
needed ids that only root may name. `FS_SPAWN` had no word for them: a
call carries the operation and three words, and `spawnf(path, args, n)`
uses all three. Packing an id beside `n` would have limited ids, which
`setuid` and `chown` take whole (the packing the kernel's `spawnas`
rejected: [spawnas, and one rule for
setgid](2026-12-01-spawnas-and-one-rule-for-setgid.md)), and changing
`FS_SPAWN` to take a record would have changed every caller for one that
needs it. So a new operation, `FS_SPAWNAS`, takes a record: the
arguments, their length, and the kernel's `RA_` record, read with
`copyin` as `utimes` reads its times. `FS_SPAWN` is unchanged and
`FS_PROTOCOL` stays 5: adding an operation does not move it (FS_STATFS,
[system tools](2026-11-23-system-tools.md); FS_RENAME, [cp, mv, head,
grep and touch](2026-11-22-cp-mv-head-grep-and-touch.md); [umask kept by
the file server](2026-12-01-umask-kept-by-the-file-server.md) says when
it does).

- **The file server checks the caller, not the kernel.** The server is
  root to the kernel, so the kernel's `spawnas` would take any id from
  it; whether its client may name one is the server's question, asked
  before the path is looked up, so a refused call starts nothing.
- **The kernel's record, inside the server's.** The ids sit at
  `SA_RUNAS` in the order `spawnas` reads them, so the order is defined
  once. The server copies the caller's record whole into its run-as
  buffer and hands the kernel the `RA_` record inside it, copying no
  field; `FS_SPAWN` fills the same buffer with its arguments and
  `KEEP_ID`s, so one `spawn` serves both, taking no arguments. It is
  also the smaller shape. On the tree before format 4, when four pages
  (68,890 trytes) were the server's limit, a version that read the ids
  into an array and wrote them back measured 69,384 trytes, and this one
  68,775 (2026-12-01, `fs_end - V_USER` in a `shell.s` listing). Format
  4 (#145) took the server to five pages (`FS_PAGES`, 88,573 trytes);
  with this design, after the full-disk reserve (#148), it measures
  77,343 (2026-12-02, the same way). The array version was not measured
  there.
- **A setuid or setgid file has the last word** on the effective and
  saved ids, as a Unix exec after `setresuid` would; the real ids are
  what was named.
- **Real ids, so that svcd changes none of its own.** The first version
  named only the user, and svcd set its own real user id to the
  service's around each spawn, so that the service would not keep a
  real id of 0 to `setuid` back to. While it did, the service's user
  could SIGKILL svcd, since the signal rule matches the target's real
  and saved ids, and a review reproduced it (tests/test_svcd_review.py).
  With the real ids in the record (the kernel's `RA_RUID` and
  `RA_RGID`), svcd lends only its supplementary groups, which the
  signal rule does not look at.
- **No arguments at all.** The server's `spawn` first took `(args, n,
  uid)` as three `i64`s: each takes two registers on the 32-bit target,
  the machine has six for arguments, and what did not fit arrived wrong
  (every spawn failed with `E_FAULT`). It takes none now: what it starts
  with waits in the run-as buffer. Keep a Rust function of the server
  or kernel to a few words of arguments.
