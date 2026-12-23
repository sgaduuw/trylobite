# 2026-12-10 · Builds name the crates through a link in the project (#248)

The same commit built to different programs in different worktrees:
httpd came out at 62,300 or 62,340 trytes, and the program cache, keyed
by contents, served one checkout's build to another's.

- **Cause:** cargo hashes a path dependency outside the project's
  directory by its absolute path, and that hash is in every symbol the
  crate defines. trystd and the libraries sit outside a program's
  project (in `$TMPDIR`), and tryfs, trysys and trynum outside fsd's and
  ipd's. Different names reorder the translation, and so the image: at the
  paths tried, httpd alone moved (by 40 trytes), and only at some paths;
  the IR of every crate moved at every path.
- **Fix:** each project has a `root` link to the checkout
  (`toolchain.link_root`) and names the crates as `root/crates/NAME`.
  Cargo hashes those relative to the project. `cargo_env` maps `root`
  to `/trylobite`, so the paths in panic messages are the same as
  before. fsd and ipd now build from a copy of their manifest in the
  work directory (`server.project`), since their own directories are
  where cargo found the crates by `../../crates`; the sources, the
  toolchain pin, `include/` and the lock are links, so a lock cargo
  changes is written in the crate's own.
- **Not changed:** the kernel. Its crate hashes never depended on the
  path (its dependencies are crates.io's), and its `trykern.s` differs
  between checkouts only in comments that name the work directory.
- **The check** is `tests/test_path_independent_builds.py`: it builds a
  program's IR and the translation of each server and of the kernel
  from two copies of the checkout at different paths, and the digests
  must match. It failed on c46fdaa for the program and the servers (the
  kernel's case passes, as it should), with every build succeeding. The issue's
  suggestion, to rebuild a sample and compare it with the cache, passes
  inside one checkout, where fresh and cached builds agree.
- **Numbers** at one path, against c46fdaa: every program byte for byte
  the same (99 of 99), `make benchmark` 191,528,948 steps both, the
  kernel's room the same. Other paths may differ from before: one
  now builds what every path builds.
