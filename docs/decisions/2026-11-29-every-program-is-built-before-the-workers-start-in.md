# 2026-11-29 · Every program is built before the workers start, in parallel

The controller built the 61 programs of `bin/` and `sbin/` one at a
time (70 seconds cold), and left the test-only ones (`tests/*.rs`,
`dnsd.tc`, `crash.s`) to the first test that used one: 20 to 40 seconds
of cargo inside that test's timing, and two workers could build the same
one at once.

- **`prebuild(sources, jobs)`** (`tests/kernel.py`) builds `bin_sources()`
  and `own_sources()` (every source directly in `tests/`: a glob, so a
  new test program is covered without a list to keep) through `built`,
  so the cache keys and its atomic write are unchanged. The crypto
  programs go first, since they take longest.
- **A pool of processes, not threads, each with its own
  `TRYLOBITE_RUST_DIR`** (`build0`...), because builds that share a
  target directory clean each other's IR away (`rust_ir`). The cost is
  that each directory builds core once; the directories stay between
  runs, as a worker's did. Workers now build no Rust, so theirs stay
  unused when everything is prebuilt.
- **At most `PREBUILD_MAX_JOBS` (4) processes**, however many workers:
  each slot's directory is 270 to 295 MB kept for good (core and alloc
  built for the target) and runs a rustc with threads of its own, so more
  of them on a large machine cost disk and memory for little time.
- With one process (`-n 1`) it builds serially in the controller, as
  before; without `-n` nothing is prebuilt, as before.
- A program that does not build stops the run with its error, before
  any test (`pytest.exit`), rather than failing the first test that
  needs it.
