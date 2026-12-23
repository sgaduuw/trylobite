# 2026-12-22 · Single-user: `boot -s`

detrytus' boot ROM has a `boot>` prompt, and `boot -s` there starts the
kernel with `a2` = 1. Init then starts root's shell before it reads
`/etc/init`, and goes on with the boot when that exits (docs/kernel.md,
The shell), as OpenBSD's does. It is the way back in from an
`/etc/init` that does not boot, which matters more once the `login` line
is on.

- **The flag goes to init in `a0`.** Init has no arguments, so argc's
  register was 0 and free. The kernel does nothing with the flag itself.
  Rejected: an argument `-s`, which Unix would use, since spawn copies
  arguments from a parent's memory and init has no parent.
- **Before `/etc/init`, not after it with parts left out.** Whatever is
  wrong in the file cannot matter if it has not been read, and the
  second half of the boot is then the ordinary one, not a copy.
- **The pipe server too**, though `/etc/init` usually decides that:
  without it a repair shell has no `|`. It is still up afterwards, on a
  disk whose `/etc/init` does not name it.
- **No password.** The one who types at the boot prompt owns the
  machine: they could as well edit the disk. A container's console has no
  size, so it has no prompt.
- **It needs `/bin/sh` and a file system that mounts.** With either gone
  init says `cannot start /bin/sh` and powers off, as it always has; the
  host's `tools/fs.py` is for that.

The tests type at a live console (`boot_typing`, tests/test_boot.py),
since the ROM asks nothing of a run with `--input`.
