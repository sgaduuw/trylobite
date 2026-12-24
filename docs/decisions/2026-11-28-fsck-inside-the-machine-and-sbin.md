# 2026-11-28 · fsck inside the machine, and /sbin

Eelco asked for an fsck that runs inside the machine, and for the
system's programs to start living apart from the user's.

- **fsck reads the disk itself, read-only, through the disk server.**
  The file server keeps the disk, so fsck could have been a call to it,
  but the checker (`tryfs::check`) needs a heap and `core::fmt`, and the
  file server is held to four pages. Reading blocks from `disk` into
  fsck's own block windows costs the server nothing. The checker moved
  from tryfs's `std` feature to a new `alloc` one, so `sbin/fsck.rs` runs
  the same code as `tools/fs.py check`.
- **A snapshot for free from copy-on-write.** Nothing a superblock's
  root reaches is written over until a newer superblock is on the disk,
  so if `SB_SEQ` is the same before and after the check, every node read
  was the committed tree's. If not, fsck checks again, up to three
  times. File data is copied on write too (2026-12-02), and the checker reads
  none.
- **No repair yet.** Repairs must go through the file server, which
  holds its own counts and free blocks in memory; that is a larger
  change, listed in docs/filesystem.md's Later.
- **fsck is about 58,000 trytes**, three pages, well past the
  ~9,800-tryte guide for tools: it is run alone, by hand, never in a
  pipeline, so its size costs little.
- **/sbin.** `sbin/` holds the daemons `/etc/init` starts (`dhcp`,
  `ntpd`, `telnetd`, `httpd`) and the machine's admin tools (`fsck`,
  `ifconfig`, `ntpctl`); `tools/fs.py put` and the tests put a program
  from a directory named `sbin` in `/sbin`. With no users, everyone is
  the administrator, so the default `PATH` is `/bin:/sbin`, in the shell
  and in trystd's `Command`, and Tab completes from every `$PATH`
  directory.
