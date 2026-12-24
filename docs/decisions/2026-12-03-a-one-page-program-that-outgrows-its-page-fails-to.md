# 2026-12-03 · A one-page program that outgrows its page fails to assemble

- **The hazard**: an image takes one page unless its first word
  (`IMAGE_PAGES`) says more, and the next image starts right after. A
  one-page program whose last tryte passed `V_USER + 9841` was assembled
  over the next image's size word, and the build still passed. Measured
  by Sherlock: the boot panicked with a kernel trap, or `SYS_SPAWN`
  answered a pid for the wrong image, which is a call that reported
  success without having happened.
- **The guard**: each one-page image ends with a label and
  `.assert X_end <= V_USER + 9842`, as diskd, consd, piped, netd and ipd
  already did. Added to init, ping, pong, pingpong and demo's init. In
  the test harness `build()` adds one to prog0 to prog2 ("test program N
  outgrows its one page"). It is in `build()` and not `find_servers`,
  because `disk_program` shares `find_servers` for programs of several
  pages. fsd keeps its own, since it declares its size. 9,842 stays a
  bare number, as in those servers: `layout.s` has no constant for a
  page's upper half.
- **Boundary**: the page's last tryte is `V_USER + 9841`, so the end
  label may be `V_USER + 9842`. `.org` takes a word's centre, so
  `.org V_USER + 9840` puts the next tryte at `V_USER + 9839`; the
  tests use that to land the end exactly.
- **The kernel's side**: `image()` halts the boot walk with
  `program image N has a bad size word: X` (`HALT_NOINIT`) when
  `IMAGE_PAGES` is below 0 or above `1 + LEAF_HALF`, the most an address
  space holds. It still trusts a size inside that range: an image is a
  build artifact, and the assemblers' asserts are the real check. A walk
  that stays inside a smaller RAM is still caught by the too-little-memory
  check.
- **Not done**: `CALL_` in the harness still passes a failed lookup's
  error to `SYS_CALL` as a pid, which is how a lost server name showed up
  as `E_NOPROC`. With the size guard nothing known reaches it.
