# 2026-12-22 · fsd in Tryst

**Why.** Tryst's stage 3 (closures, iterators, the heap) moves the servers
and programs, fsd first, and fsd is the code that shows whether the
language costs what the Rust build does: it is the hot path of every file
call, and `make fsbench` counts it.

**Decision.** `tryst/fsd` is `servers/fsd` in Tryst, on the Tryst tryfs,
for the same protocol, disk format and permission rules, and it is the
default: `FSD_IMPL` is `tryst`, and `servers/fsd/fsd.s` includes it
through the generated `servers/fsd/fsd-impl.s`. The Rust fsd stays,
built by `FSD_IMPL=rust` and by a CI job of its own (`fsd-rust`, the
whole suite), until the owner removes it (done the same day: [The Rust
fsd removed](2026-12-22-the-rust-fsd-removed.md)); until then a change
to fsd's behaviour is made in both, as tryfs's is (AGENTS.md). The
kernel image is the one that differs: the guest's tests run against
either, and the suite passes on both. What changed shape, and why:

- A mode is a binary set, which the Rust reads as trynum's `B32` with
  binary operators and Tryst has none of. Bit k of a mode is the digit
  `mode / 2^k % 2`, and a set's union, intersection and difference are
  sums of such digits (`mode.tst`). A word no mode can be, negative or
  past 32 bits, has no bits, as `B32::from_word(mode).unwrap_or_default()`
  reads it. The server asks for one named bit (`MODE_SETGID`, `MODE_SETUID`,
  `MODE_STICKY`) on most calls, so `has_one` and `without_one` take it in
  one division rather than a walk of the bits; they trust that the bit is
  a power of two (a check would be steps on the hot path), and a test
  holds each bit the server names to be one. `mode_table.tst`, which a
  host program wrote from the Rust's own functions, holds every mode the
  arithmetic gives to the Rust's answer, row for row.
- Where the Rust lends a value to a closure inside tryfs (`with_inode`,
  `walk_path_with`, `note_read`, `write_at`), tryst/tryfs has its own
  shape (a cache slot read in place, a `Search`, a `Clock`, and a write
  begun and ended around the copy), and fsd's calls follow it.
- The kernel's calls and fsd.s's leaves are `extern fn`s and `extern
  static`s (`sys.tst`). The Rust passes a call's words through six words
  at `tp` because its 32-bit target would cut a word in a register; a
  Tryst word is a register, so `fs_syscall` takes the call in `a0` to
  `a5` as the kernel does. The Tryst section has no start code, so the
  host supplies `tryst_panic` (`servers/fsd/fs_tryst.s`), which ends the
  server as a Rust panic does, and `fs_tmove` and `fs_tfill`
  (`servers/fsd/fs_tcopy.s`), which the Tryst test image shares.
- `Fs::settle`'s two checks that the kept counts of the used and held
  blocks agree with a walk of the words are `debug_assert!`s in the Rust,
  so the release server has neither. The Tryst port had them as `assert`s,
  which run in every build and, on every call that changes the disk, walk
  both sets (about 11,000 steps at 6,300 blocks in use, enough to cost the
  port its lead over the Rust server there), and stop the server where the
  Rust carries on. They
  are gone; `counts_ok` (`tryst/tryfs/common.tst`) holds the counts in the
  tests, and `tests/test_fsd_build.py` fails if the server's section calls
  `Bits::count` at all.
- The Tryst section is checked as the Rust translation is: the deepest
  chain of calls must fit the stack the server maps at boot
  (`tools/server.py`). At 4190fab it takes 5,838 of 29,508 trytes, a write
  through `Fs::put` down to the disk call.
- `tryst/tryfs/layout.tst` is generated and git ignores it, so
  `tools/server.py` writes it when it is missing or older than what it
  is written from, and pytest's own build, which is not make's, no longer
  fails on a clean tree.

**Measured.** `make fsbench` and `make benchmark`, one hart, seed 1958,
no JIT, detrytus pinned at 4190fab, in steps:

| | Rust fsd | Tryst fsd |
|---|---:|---:|
| boot | 1,860,009 | 1,597,490 |
| create (2,000 entries) | 155,279,290 | 125,849,540 |
| ls (2,000 entries) | 149,537,824 | 128,799,677 |
| lookups (1,000) | 27,855,435 | 25,495,283 |
| make benchmark | 152,783,833 | 145,857,714 |

The Tryst build first took 30 to 46% more steps than the Rust. Three
changes in the port closed it: `holding` as an index loop, the single-bit
`has_one` and `without_one`, and the root table read and written by field
(`read_root` and `write_root`), and in detrytus' compiler inlining by
cost, constant folding and `tfill` for repeats (#218) did the rest. #216,
which emits a crate's statics only where code uses them, did not move the
count: without it tryfs's test disks overflowed the image, so the server
could not link.

**Left open.** Removing the Rust fsd is the owner's call. The hand-kept
parity between the two grows with every change until it is made. (Made:
[The Rust fsd removed](2026-12-22-the-rust-fsd-removed.md).)

**Tests.** The suite on both builds (`uv run pytest -n auto --dist
worksteal`, and again with `FSD_IMPL=rust`: 2,737 passed, 1 skipped and 2
xfailed each), `make tryst-test` (which has
`tryst/fsd/tests.dti`: the mode arithmetic against the Rust's table, and
`who`, `win` and `sys`), and `tests/test_fsd_build.py` for the build.
