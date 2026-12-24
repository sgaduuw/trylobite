# 2026-11-29 · Programs of any size

Eelco: trylobite should be modern, and its limits felt self-imposed.
The first to go was the program size: nine blocks (177,141 trytes),
what the file server's nine windows held at once, which `sshd` had
nearly reached.

- **Loaded in rounds, not through more windows.** `spawnw` takes what
  the caller's windows hold and leaves the process `ST_LOADING`; the
  caller reads the next blocks into the same windows and hands them over
  with `loadw` (64) until the image is in, and the process starts. RAM
  for the file is never held twice, the windows stay the file server's
  cache, and the caller needs no more windows for a larger program. The
  model is Fuchsia's: make the process, fill its memory, start it. A
  process that is still loading cannot run, is not woken by signals
  (`interruptible`), can be killed, and ends if its loader does
  (`loader_ended`, from `wait::bury`).
- **The heap starts after the image**, as Unix's break follows the
  program's data, so an image may take any number of pages; `brk`
  checks against the top of the leaf table (`USER_TOP`) only, and
  `brk(BRK_QUERY)` is how a program finds the start (the file server
  did not ask before). The block windows and device pages moved to the
  bottom of the leaf table (`V_BLOCK` = leaf entry `-LEAF_HALF`), out of
  the image's and heap's way.
- **The leaf table is the record of a process's pages.** `PCB_XPAGES`
  and `PCB_WINS` are gone: `user_at` reads the leaf entry for any
  address in the process's half of the mid table, `release` walks the
  image, heap and window entries, and `PCB_MAPPED` counts pages for
  `ps`. The record is 18 words smaller.
- **The limit is now the address space**: `LEAF_HALF` (3,280) pages
  above `V_USER` for image and heap together, some 64.6 million trytes
  (`E_2BIG` past it). More would mean a process with several leaf
  tables, which is a larger change.
- `detrytus ll` emitted an `addi` with an offset past 16 trits once
  `user_at` subtracted the address space's base (detrytus#89).
