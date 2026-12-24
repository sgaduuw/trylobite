# 2026-11-29 · CI keeps the detrytus it built

Superseded by [CI downloads detrytus](2026-12-24-ci-downloads-detrytus.md).
The cache and its check stay, for a pin with no published binary.

"Install detrytus" built it with cargo on every run, 55 to 94 seconds.

- **It is cached** (`actions/cache`), in `~/.detrytus` (`tools/install-detrytus
  --root`), keyed on the runner's OS, `detrytus.rev`, `rust-toolchain.toml`
  (the Rust it is built with) and the install script. A new pin is a new
  key, and there are no `restore-keys`, which would restore another
  pin's binary: moving the pin always rebuilds.
- **The binary the tests use is the one cached**: the directory is put
  first on `PATH`, and "Check detrytus" fails the job unless cargo's own
  record of the install (`~/.detrytus/.crates.toml`, which a hit restores
  with the binary, `?rev=<sha>#<sha>`) names `detrytus.rev`, and
  `command -v detrytus` is that directory's. The record is cargo's, not
  something the workflow writes from `detrytus.rev`, so a wrong
  restore does fail it. The program cache's keys already hash the binary
  (`tools/fs.py`).
- Not testable from here: the first run after this change builds and
  saves, the next on the same pin shows "Cache hit" and a skipped
  "Install detrytus".
