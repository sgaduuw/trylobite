# 2026-12-06 · The guest test programs and `derive-debug`

The owner ruled on the two open points of the Rust subset (#210).

- **`derive(Debug)`**: `Debug` may exist only in the host test build.
  Write it as `#[cfg_attr(test, derive(Debug))]` on the type where it is
  defined, so `cargo test` gets it and nothing trylobite builds does; a
  plain derive is outside the subset, and so is any `Debug` in code
  trylobite builds and runs, its own test programs included. The 56
  test-only derives move to `cfg_attr` in each crate's migration PR; the
  three in normal code (`io::ErrorKind`, and the hand-written `io::Error`
  and `PoisonError` impls) go when the `unwrap()` calls that need them are
  replaced, which `core-fmt` reaching zero requires anyway.
- **The guest test programs are in scope.** The `tests/*.rs` programs are
  built for detrytus and run inside trylobite, so they follow the subset.
  All 30 are guest programs (each has a `main`, none is `cfg(test)`), so
  the rule is the path: top-level `tests/NAME.rs`; a `tests/` directory
  inside a crate is still host test code. The baseline rose by the new
  scope, not by new code: `int-binary` 103 in 29 files, `fmt-macro` 109 in
  12, `alloc-other` 5 in 2, all in `tests/*.rs`. Merging main brought
  #205's `tests/tcpfill.rs` and `tests/tcplimit.rs` (and one more count in
  `tests/tcpmany.rs`) into the same scope: `int-binary` 24 and `fmt-macro`
  6 more, raised by hand for the same reason. Undo this only by moving
  the programs out of the system's tests, which would also take away what
  they test.
