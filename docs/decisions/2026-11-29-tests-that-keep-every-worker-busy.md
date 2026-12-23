# 2026-11-29 · Tests that keep every worker busy

CI took 25 minutes for a suite whose work, spread evenly, takes six.
`--dist load` gave one worker all twelve `test_ssh.py` tests in one
chunk, and the other three idled for most of its 575 seconds.

- **`--dist worksteal`**, passed by CI (`pytest -n auto --dist worksteal`;
  not in `addopts`, which would make `pytest -p no:xdist` fail on an
  unknown option): a worker that runs dry takes tests from the tail of
  another's queue.
- **The slow modules start first** (`SLOW_FIRST` in `tests/conftest.py`,
  `test_ssh`, `test_login`, `test_harts`, `test_boot`; refreshed at detrytus
  f31c9b6, whose 3-hart fix took telnet and crypto out of the slow set),
  and only under
  xdist (the worker's `workerinput`), so a plain `pytest -x` keeps the
  files' order. What happens: worksteal gives each worker a contiguous
  slice of the collected order and steals from the tail of the others',
  so the slow tests head the first workers' slices, and the short tests
  behind them are what the rest steal. It is not an even spread of the
  slow ones (that was measured and was worse), and slow tests still
  start late in a run; it evens out the end, 657 s against 710 s in
  review's measurement. A short list kept by hand, rather than a marker
  on each test or recorded timings, because a marker would have to be
  added to every new slow test and timings need a cache CI does not
  keep; the cost of a stale list is only the old order, and
  `tests/test_ordering.py` fails if a name is not a module any more.
  Refresh it from `--durations`.
- Nothing is skipped or loosened: the same tests run, in another order,
  and they were already independent of order under xdist.
