# 2026-12-13 · Only the file server may use the disk (#275)

diskd served `DK_READ` and `DK_WRITE` to any caller that looked up
`disk`, so any user could read every file's blocks, whatever their
modes, and rewrite inodes, extents and superblocks (a leaf's sum is
linear, so a careful writer kept the parent's recorded sum valid).

- **A descriptor, not a pid check.** The disk server serves only
  descriptor calls (`IO_READ`, `IO_WRITE`) on its one handle, and gives
  the descriptor (`DK_OPEN`) only to its parent, init. A descriptor
  cannot be forged (`call` refuses `IO_` operations), so the kernel
  enforces the rule; it is the capability shape descriptors already
  have (2026-11-22, Files in the kernel's descriptors). Chosen over
  diskd being told its client's pid by init, which a restart of the
  file server would race, and over a new kernel call limiting who may
  call a registered server, which would add kernel state for what
  descriptors already do. Plain calls, and `DK_OPEN` from any process
  but the parent, are `E_PERM`. `DISK_PROTOCOL` moves to 2.
- **Init brokers it.** Init opens it each time the disk server
  registers (a server that ends takes its handles), keeps it as
  `DISK_FD` (`NDESC - 1`, clear of the low descriptors programs use)
  marked `FD_NOINHERIT`, and clears the mark only around the spawn of
  the file server. A restart of the file server alone inherits the same
  descriptor; a restart of the disk server restarts the file server
  after it, which init already did. The file server no longer looks up
  `disk`; init checked the protocol when the disk server registered.
- **fsck reads through the file server.** `sbin/fsck` read the disk
  itself through diskd. It now calls `FS_BLOCK(block, buffer)`, root
  only, which reads the block from the disk into a heap page of the
  file server's (taken at the first call, so a machine that never runs
  fsck pays nothing) and copies it out. Not from the server's windows:
  a dirty window, a superblock above all, is ahead of the disk, and
  fsck's check of the commit before and after relies on reading what is
  committed. A new operation, so `FS_PROTOCOL` stays (adding one does
  not move it). Chosen over a read-only descriptor for root, which
  would leave every root process raw read access.
- **The other device servers.** The console server serves everyone by
  design: there is one console, its readers are gated by the foreground
  and `SIGTTIN`, and its handle is a terminal, not a store under
  another server's permissions. The network server has the same hole
  as the disk had (any process can send and read raw frames, under
  ipd's back); it has its own issue, to fix the same way, with ipd
  inheriting the descriptor.
- **Tests.** `tests/kernel.py`'s builds with files open the disk in
  program 0 (`OPEN_DISK`), spawn the file server, then close it, so a
  test still starts with no descriptors; disk-server tests open it in
  program 0 and call it with `disk_io`.
