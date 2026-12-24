# 2026-12-12 · Every Rust build refuses the binary coprocessor (#263)

Review found a program the subset checker passes that still used binary
floats: `tests/refused/rsecs.rs` has no `f32`, `f64` or float literal, but
`Duration::as_secs_f64` is `f64` arithmetic in `core`, inlined into
`main`. With page −15 unmapped it built and then faulted (cause 8, a
store to −295,254, the coprocessor's operand A). Eelco chose the
long-lived fix over a wider source rule: detrytus gained `ll
--no-binary-float` (detrytus 358a35f, on a branch until it merges),
and tools/fs.py, tools/kernel.py and tools/server.py pass it, as does
`translated` in tests/test_trynum.py.

- **The subset rule is the guide, the option the guarantee.** The rule
  tells a writer what to use instead (`Float`); the translator refuses
  whatever code would reach the device, wherever it came from, naming
  the function and the IR line. `tests/test_float.py` builds `rsecs`
  and parses the refusal: `@main`, `uitofp ... to double` (red with
  the option left out: it built).
- **The kernel and the servers too:** neither may touch the device, and
  both build clean with the option (the full suite).
- **`tests/refused/`, not `tests/`:** the suite's prebuild builds every
  `tests/*.rs` before the workers start, and one that does not build
  stops the run. rsecs sits a directory down, out of that glob; the
  subset checker's guest pattern (`tests/[^/]+\.rs`) no longer covers
  it, which loses nothing, since it passes the subset by design.
- **detrytus.rev** stays at a633d02 until the detrytus pull request
  merges; the pin moves then, as its own commit. Until it does, a build
  with the pinned detrytus fails on the unknown option.
