# 2026-12-24 · CI in shards behind one check

CI took 17 to 29 minutes, and one job, `test`, was all of it: pytest for
12 to 21 minutes, after 3 to 4 of tryfs's cargo tests (six runs of
2026-12-23 and 24). Runs of about the same tests took 12 minutes of
pytest on two runners and 17 to 19 on the other four, and a job cannot
choose its runner, so the way to a shorter run is less work in each job.

- **Three shards**, `TRYLOBITE_SHARD=1/3` to `3/3`: `tests/conftest.py`
  keeps every third test of the collected order. By a whole run's
  durations (3,807 tests, an M3 Pro, `--durations=0`) they hold 31, 38 and
  32% of the work. No recorded timings and no plugin, for the reasons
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

`tryst` (6 to 13 minutes) is likely the longest job now. Its five images
could go to two jobs; that waits for a measurement of each.
