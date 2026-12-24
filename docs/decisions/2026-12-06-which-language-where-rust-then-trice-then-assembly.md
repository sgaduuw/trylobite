# 2026-12-06 · Which language where: Rust, then Trice, then assembly

The owner had kept Rust for its safety and set Trice aside, then asked
whether Trice could serve where Rust is not possible. About 3,900 lines
of hand-written assembly remain, and the #210 migration touches none of
it. The rule, in `docs/roadmap.md`:

- **Rust wherever it works,** including the five servers still in
  assembly (`init`, `consd`, `piped`, `netd`, `diskd`), which move to
  Rust as ipd did (#194). Trice would port them faster but give up the
  safety Rust was kept for. (Superseded 2026-12-23, see "The assembly
  servers go straight to Tryst": they skip Rust.)
- **Trice where Rust is a poor fit but a compiler still beats hand
  assembly:** the speed leaves Rust calls into (`servers/fsd/fs_find.s` first, as a
  pilot), which are assembly only because Rust was slow on the binary
  path. Trice works in words and trits natively and goes to detrytus
  without LLVM.
- **Assembly only where nothing else can work:** trap entry and exit,
  context switches, boot entry, locks, the boot ROM (about 650 kernel
  lines plus `firmware/boot.s`).
- Open before the first Trice leaf: the calling convention for words
  between Rust (an `i64`, two registers) and Trice (one word, one
  register).
