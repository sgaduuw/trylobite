# 2026-12-01 · umask kept by the file server

- **In the file server, not the kernel.** The file server already keeps
  each process's current directory, learns of a process's end, and is
  where `spawnf` makes a child, so the umask rides on all of that. The
  kernel would have needed a process-record field, a system call and a
  register for a value only the file server reads. It is the same
  per-process state as the cwd, with the same lifetime.
- **0o022 for a process the server never saw.** A child of `spawn` (the
  kernel's, from an image) or of a `spawnw` caller other than the server
  has no inherited mask, and an empty slot must mean something safe:
  0o022, Unix's usual default, so such a process does not make
  group-writable files. A server restart resets everyone to it, as it
  resets every current directory to the root.
- **`KEEP_ID` is the read.** `umask(KEEP_ID)` returns the mask and
  changes nothing, as `chown` uses it for "leave this one", so a
  caller need not set a mask to read it (Unix's set-and-restore, which
  races with anything else making files in the process).
- **A program makes its own-use files with the mode it wants.** Any
  program inherits its caller's umask, setuid or not, so a file it
  makes for its own use (passwd's new `/etc/shadow`, an ssh key, the
  shell's `$(...)` file) is created with that mode, 0o600 for a private
  one, not chmodded to it afterwards: a chmod leaves a window, and a
  descriptor taken in it is checked only at open, so it outlives the
  chmod. A public own-use file (`known_hosts`, a `.pub`) asks for 0o644,
  a cap, so a caller whose umask is 0o002 does not get a group-writable
  one.
  The same holds for any copy of a file: `cp` and `tar x` open the new
  file with the source's (or member's) permission bits, `& 0o777`, so
  setuid, setgid and sticky are dropped at creation. A chmod follows the
  data: for cp it restores the bits whole (the umask took a share at
  creation) and still drops those three, as Unix's cp does; only `tar x`
  adds them back there. They had created at the default mode and chmodded
  after the data, so a copy of a 0o600 key was readable, at umask 0
  writable, by anyone for the whole copy (tests/modegrab.rs races it).
  `tar x` makes a directory member with its bits too, or another user
  could plant a file in it and have a private member written into
  theirs (tests/dirgrab.rs); parents the archive does not name stay at
  the default mode, as in GNU tar.
- **The mode is validated only when a name is made.** `open` of an
  existing file ignores a mode a caller had no reason to set, so one
  that leaves junk in the register still opens what exists; only a
  create can be refused for it (`E_INVAL`).
- **`FS_PROTOCOL` moved to 5**, where adding `FS_STATFS` did not: that
  was a new operation no old client sends, but `open` and `mkdir` now
  read a register (a5, a4) an old caller leaves as whatever was in it,
  so an old client against a new server would create files with junk
  modes, or fail with `E_INVAL`. A changed meaning of an existing call
  moves the number.
