# 2026-12-06 · Self-hosting, packages, static programs

The owner wants trylobite to build its own kernel, userland and
toolchain in the running system, as the BSDs do, and to update by
package rather than by rebuilding the world. `docs/roadmap.md` has the
plan; the decisions:

- **Rust stays.** The owner wants its safety, so trylobite code is not
  moved to Trice. rustc cannot run in trylobite (millions of lines, a C++
  LLVM, gigabytes), so the in-system compiler will be a new one for a
  written-down subset of Rust, emitting detrytus code directly, with
  `usize` a word. Host rustc keeps checking the same source in CI.
  Rejected: a ternary Rust fork (a rustc backend or LLVM target, far too
  large, as detrytus CONTEXT already found); Trice made safe (it would
  leave the Rust code and the shared `tryfs` crate behind).
- **Every program is static.** Shared libraries would need non-linear
  relocations at load time, position-independent code or fixed library
  addresses, and a dynamic loader. Pruning per program, no indirection,
  self-contained packages and less to attack outweigh re-shipping the
  users of a fixed library. What has to be fixed in one place goes in a
  server. If duplicated code ever costs too much memory, processes
  running the same program share code pages, after measuring.
- **One package per program,** with contract versions (system call ABI,
  server protocols, disk format) in its metadata, content-addressed and
  reproducible builds, atomic installs and snapshots for rollback.
  Packages built on the host come before self-hosting.
- **First steps:** the Rust subset with a lint, the `Word` type (#208),
  new tools in Rust.
