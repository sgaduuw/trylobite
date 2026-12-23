# 2026-11-28 · The file server checks permissions

The second part of users: the mode, owner and group every inode has
had since the B-tree are now enforced, by the file server, as Unix
does (docs/filesystem.md, Permissions).

- **The server asks the kernel each call.** A `getcred` per file call
  is a few hundred steps against tens of thousands for the call
  itself, and it is never stale: a process that changes its ids is
  checked by the new ones at once. Descriptor calls ask nothing, since
  the check was at `open`, as on Unix; that is also what lets a
  setuid program hand a file it opened to its child.
- **The walk checks each directory.** `tryfs`'s `walk_path_with`
  takes a test for each directory it searches, so search permission
  is checked where the names are looked up, with no second walk; the
  host tool keeps the plain walk and checks nothing.
- **What is made is the caller's.** `Fs::owner`, set per call, stamps
  new inodes; the mode is still the fixed 0o644 or 0o755, as there is
  no umask yet.
- **Programs need an x now.** The host tool makes program files 0o755
  (`MODE_PROGRAM`), and `cp` keeps a file's permissions, so a copied
  program still runs; root needs any x bit to run a file, as on Unix.
- **Sticky directories** cost a few lines and make a shared `/tmp`
  safe, so they are in; setgid directories and programs are not yet.
