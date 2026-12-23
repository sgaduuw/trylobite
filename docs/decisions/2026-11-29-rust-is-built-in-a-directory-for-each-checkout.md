# 2026-11-29 · Rust is built in a directory for each checkout

The Rust work directories (`rust_ir`) were named by user and slot
(`trylobite-rust-<uid>`, `-gwN`, `-buildN`), and the `Cargo.toml` in
them names one checkout's sources by absolute path. Two checkouts of
the repository on one machine (agents' worktrees) building at once could
compile each other's source and keep it under their own key, and the
fallback to the newest `<crate>-*.ll` by time could pick another build's
IR.

- **`fs.rust_work_dir(slot)`** puts a digest of the checkout's path in
  every name (`$TRYLOBITE_RUST_DIR` still overrides, as the tests' slots
  do through it). Old directories in the temporary directory are
  orphaned: delete `trylobite-rust-<uid>*` without the digest.
- **`rust_lock`** holds the directory from `cargo clean` to the end of
  `detrytus ll` (an `flock`), so a second build in it, another run of the
  same checkout, waits instead of cleaning the IR away.
- **`find_ir`**: a crate cargo named by hash gets only that hash's IR, or
  none. The program itself has no hash (its staticlib's file has none),
  so it still takes the newest IR of its name, but only one written since
  this build started. The same six programs build to the same bytes with
  the old and new lookup.
- **The kernel's and file server's builds too**: `tools/kernel.py` and
  `tools/server.py` built in `trylobite-kernel-<uid>` and
  `trylobite-fsd-<uid>`, with the same problem. The naming and the lock
  are one helper now, `toolchain.work_dir(kind, slot, root)` and
  `toolchain.locked(dir)`, which `fs.rust_work_dir`, the kernel's and the
  server's `work_dir` use; both builds hold the lock from `cargo clean`
  to the end of `detrytus ll`. `trykern.s` and `fsd-rust.s` built in the
  new directories are byte-identical to the old ones.
