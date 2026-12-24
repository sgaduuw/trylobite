# 2026-11-29 · Bigger kernel tables

The process table lived in the kernel's one data page, so `NPROC` was
27, and the records' fixed offsets held `NDESC` 9 descriptors and
`NHANDLE` 27 handles; the file server kept `NFILE` 27 files open. A
modern system runs hundreds of processes and lets each open many
files.

- **The table has pages of its own.** `rk_page_init` takes them right
  after the program images, one run of the direct map, clears them and
  leaves `procs_at`, `epochs_at` and `seen_at` in the data page saying
  where the table, each slot's epoch and each hart's seen epochs are.
  243 records of 2,535 trytes and the epochs take 32 pages.
- **243 processes, 81 descriptors, 243 handles, 243 open files.** Fixed
  sizes still, as Eelco chose over tables that grow: a table that grows
  needs a kernel allocator for records and everything that walks the
  table to follow it, for a limit few will reach. `PCB_NOTES` moved
  from its fixed place below `PCB_TURN` to after `PCB_SIGNALS`, where
  it may be `NPROC` trytes long.
- **Handles are counted, not searched for.** Closing a descriptor used
  to walk every descriptor of every process to see whether its handle
  was still named, and a process's end walked them all again: with
  243 × 81 descriptors that was some two million steps per process
  ended. Now each server's record counts the descriptors naming each
  of its handles (`PCB_REFS`) and in all (`PCB_NAMED`), as Unix counts
  references to an open file; at 0 the server gets `NOTE_CLOSED`, and
  a server's end looks for descriptors naming it only if some do.
  `rk_page_init` does not clear the table's pages either: RAM is zero
  from reset, and clearing 32 pages cost boot millions of steps.
- **A run queue and a sleepers' list.** `rk_pick` walked the table from
  the last process to the next ready one, and the clock walked it for
  sleepers and alarms, on every switch: with 243 slots a sleeper woke
  thousands of steps late. Now the ready wait in a ring in turn
  (`PCB_QUEUED`; a preempted process goes to the back, after any
  sleeper whose time has come) and those that sleep or have an alarm
  are on a list (`PCB_LISTED`), both in the table's pages.
- **An idle hart leaves the last address space.** A hart waiting for
  work kept the page tables of the process it ran last; once that
  process ended on another hart, its tables were free pages, and the
  hart's next walk faulted in the kernel. The process table in the
  kernel's own page always hit the TLB and hid it; in pages of its own
  it showed on three harts. `idle` now switches to `PTBR_BOOT` first.
- **The servers stop walking every slot on every event.** The network
  server counts the sends and receives it holds, and the IP server
  notes whether any receive or connection call waits, so neither looks
  through `NPROC` entries when nothing waits there.
- **The pipe server's buffers are its heap.** With `NHANDLE` 243 it
  has 121 pipes of 729 trytes, too many for its image's page; it asks
  `brk` for them as it starts. So does the IP server for its
  per-process tables; the others' still fit their pages, and each
  server now asserts that its image does (the IP server, the build's
  last section, had overflowed its page without a word).
- **Tests.** Machines get the table's pages on top (`TABLE_PAGES` in
  tests/kernel.py; `Run.procs()` finds the table), `run` allows 20
  million steps, and tests that filled the old tables (every slot,
  descriptor, handle or file) now fill the new ones.
