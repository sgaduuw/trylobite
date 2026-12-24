# 2026-12-05 · Counted notice flags, and netd looks only where calls are held (#189)

The profile of httpd serving a file to the host (#189) found two walks
that cost every frame: about 8 of the 61 steps a byte served.

- **receive walked every notice flag to find none left.** `PCB_PENDING`
  is one flag for all notices, so the receive after a process's last
  notice walked `PCB_CLOSED`, `PCB_SIGNALS` and `PCB_NOTES` (81 words
  each of the last two) to learn that nothing waited. netd has a notice
  for each interrupt and ipd one for each notify. `PCB_NFLAGS` (the free
  word at 186) now counts the flags set in those three: every write goes
  through `Proc::flag_on` and `flag_off`, which count only a change, and
  receive counts off the one it takes. At 0 it walks none. A count above
  0 with none set mends itself to 0, so a mistake costs walks, never a
  notice. One count rather than three, as only one word was free, and
  what costs is the walk that finds nothing.
- **netd's `nt_find` walked all 243 slots** of its send or receive table,
  ten steps a slot, from the last one served round to the one call held
  (ipd's), for every frame. Each table now has the lowest and highest
  slot a held call may be in, before its count, set by the first call
  held and widened by each one after, never narrowed while any is held
  (as the kernel keeps `PCB_CALL_LO` and `PCB_CALL_HI`), and `nt_find`
  walks only those, in the order a lap of the whole table would, so it
  finds what the lap would.

Measured on main's base (detrytus 3db93aa, matched builds, the host's
curl fetching 1,476,822 bytes over `--net user --forward --live`): steps
a byte served 60.7 to 52.4; 2,099 to 2,198 KB/s before, 2,287 to 2,307
after (run to run, main alone has measured 1,829 to 2,198).

**Tests:** `tests/test_ipc.py`: a notify then a call, 40 rounds, costs
fewer than 5,050 steps a round (5,879 walking the flags, 4,250 with the
count); a mutant that never counts loses notices and fails 11 tests of
`test_ipc.py` and `test_net.py`. `tests/test_net.py`: three readers
waiting at once take three frames in turn, each its own, which fails
when a later call does not widen the slots.
