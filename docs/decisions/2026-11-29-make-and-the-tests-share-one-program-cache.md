# 2026-11-29 · `make` and the tests share one program cache

CI's "Use files from the shell" step spent 72 of its 75 seconds in
`tools/fs.py new ... bin/*.rs`, building all 61 programs again, minutes
after the tests had built and kept the same ones (`~/.cache/trylobite`).

- **The digest and the cache moved to `tools/fs.py`** (`build_key`,
  `built`, `CACHE`), where the build they describe is, and
  `tests/kernel.py` imports `built` from there: one decision, one place.
  Their keys change once, because `tools/fs.py` is one of the inputs.
- **`put` uses `built` for the files of `bin/` and `sbin/` only.** The
  key hashes the source, its directory of parts, `lib/`, `include/`, the
  toolchain pin and `detrytus.rev`, and the detrytus binary. That covers
  everything those programs include; an arbitrary file given to
  `tools/fs.py put` may include others, and is built each time, as
  before. A stale program is therefore never used: a changed source,
  library, pin or detrytus is another key (`tests/test_program_cache.py`
  changes each and checks the program is built again). The key is taken
  again after the build, and a program whose inputs changed meanwhile is
  returned but not kept: an edit that landed mid-build would otherwise
  be cached under the old source's key.
- **CI's "Programs built before" key** also hashes `tests/*.rs`, `*.s` and
  `*.tc`, which the tests build into the same cache now.
