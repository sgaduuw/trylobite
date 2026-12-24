# 2026-12-24 · CI in shards behind one check

CI took 17 to 29 minutes, and one job, `test`, was all of it: pytest for
12 to 21 minutes, after 3 to 4 of tryfs's cargo tests (six runs of
2026-12-23 and 24). Runs of about the same tests took 12 minutes of
pytest on two runners and 17 to 19 on the other four, and a job cannot
choose its runner, so the way to a shorter run is less work in each job.

- **Five shards**, `TRYLOBITE_SHARD=1/5` to `5/5`: `tests/conftest.py`
  keeps every fifth test of the collected order. By a whole run's
  durations (an M3 Pro, `--durations=0`, 3,486 of today's 4,025 tests)
  they hold 18 to 23% of the work. They were three at first, of 31 to 37%,
  and a shard was the last job in all but one of the 12 runs after
  `tryst` was split, which took 8 to 11 minutes. More would gain little:
  each spends about 2 minutes before its first test, and `checks` and
  `tryst` take 3 to 7 themselves. And each adds a runner: a run has up to
  ten at once, of the 20 that GitHub's free plan gives an account. No recorded timings and no plugin, for the reasons
  `2026-11-29-tests-that-keep-every-worker-busy.md` gives. An odd number,
  because a test's one-hart and three-hart runs alternate: two shards would
  be one of each. A shard that is not one (`4/3`) is refused, and CI takes
  the total from the matrix, so a shard dropped from its middle fails
  rather than going untested.
- **`checks`** has what needs no pytest: the cargo tests, the lint, the
  demo and the shell sessions. It restores the program cache and never
  saves it: it builds only `bin/` and `sbin/`, and a cache saved under the
  key without the tests' own programs could not be replaced.
- **`test` is now only the gate**, because that is the name `main`
  requires. It needs every other job and runs `always()`: GitHub takes a
  skipped required check for one that passed. So `tryst` and `fsd-checks`,
  which nothing required before, hold a merge back too.
- **A push to a pull request cancels the run before it.** Runs on `main`
  are never cancelled: pull requests restore the caches they save, and a
  branch may merge without being up to date.
- **A pull request of documents only skips the four jobs that build**:
  the Markdown of `docs/` and at the root (6 of the last 100 merges).
  `changes` decides it, for a pull request on `main` alone: one stacked on
  another branch keeps its check when it is moved to `main`, and would
  vouch for that branch's code. `documents` runs `tests/test_decisions.py`,
  the one test that reads them; a new test that reads a document goes
  there too. Not
  each test by the files it covers: nearly every test boots the whole
  kernel with its servers and programs in a subprocess, so nearly every
  source is an input of nearly every test, and a list kept by hand of
  which is not would, when stale, skip the test that matters.
- The steps that install detrytus, three copies and now needed in a
  fourth job, are one action, `.github/actions/detrytus`.

**The program cache's key names the detrytus binary**, by its digest, as
each program's own key does (`tools/fs.py`, `build_key`). Without it, two
runs on `main` at once, whose jobs each built a new pin's detrytus, kept
one job's binary and another's programs, under a key that then matched exactly and so was never
saved again. Nine jobs that restored such a cache built every program
again, 76 to 123 s before the first test; two that restored a cache made
with the kept binary took 14 and 20 s. The binaries do
differ: seven jobs of #387's run built one commit, and the digests the
action prints were seven. Programs of another binary are not restored at all, since none of
them could be used.

**`tryst` in two halves.** In the first run of the above it was the last
job by two minutes, 11 min 7 s of the run's 11 min 39 s. Building an image
takes 2 to 7 s (an M3 Pro); the rest is emulated steps, 212 billion of
them: 62 the sweeps, 43 the model, 40 each lib.tst's and the power cuts,
27 the reserve. The sweeps and lib.tst's are one job (102) and all the
rest the other (110), which the Makefile makes by leaving those two out
of `TRYST_RUNS`, so that a run added there is in a job without CI being
changed. The sweeps' image is one run and was the last to end, so it was
probably most of the old job already: the halves save time by as much as
it runs faster beside one image than beside three, which is not measured
yet. To go below it, the image itself must be split.
