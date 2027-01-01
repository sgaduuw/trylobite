# 2027-01-01 · The Rust library goes

Nothing that runs on trylobite was built on `trystd`, `trysys` or `trynum`'s
floats any more, after [their tests](2027-01-01-the-rust-library-tests-go.md)
and [the tests' programs](2027-01-01-the-test-helpers-are-tryst.md) went. So
they go: `crates/trystd`, `crates/trysys`, `trynum`'s `Float` with its model
and its fixture, and `lib/rust-start.s` and `lib/rust-sys.s`, the start code
and the system calls of a Rust program. `tools/fs.py` builds no Rust program:
a program is Tryst, Trice or assembly.

**What stays Rust:** the kernel's entropy pool (`kernel/rust/trykern`), the
cryptography (`crates/trycrypto`, `lib/tryst-crypto.rs`), the host's disk tool
with `crates/tryfs` and the integers of `crates/trynum`, and the host tools
`tools/rust/subset` and `tools/escape-tst.rs`.

What the cryptography took from `trystd`, it has itself now:

- The rounds of a password hash are written in decimal by a loop in
  `password.rs`, where `trystd::io::Line` did it.
- The panic handler is in `lib/tryst-crypto.rs`. There is no heap: the
  cryptography never used one, so `alloc` is not built either.
- `lib/rust-mem.s` (`memcpy` and the rest) had one user left, and is part of
  `lib/tryst-rust.s`.

**Left for a change of its own:** nothing builds `trynum` for detrytus now,
so the machine's builtins in its `sys.rs`, and `Trit`, `DWord` and `B64`, have
no user.

**The build script** that gives Rust the numbers of `include/layout.s` was
`trystd`'s, and is `crates/tryfs/build.rs` now. The kernel's crate shares it.

**A Rust build still refuses binary floats.** `tests/refused/rsecs.rs` showed
it for a Rust program. `tests/test_float.py` shows it now for the Rust that is
linked into a Tryst program, which has a flag of its own that no test held.

**What the dropped tests held.** `tests/test_rust_sys.py` ran the system-call
entry of `lib/rust-sys.s` from assembly. Breaking the kernel showed what it
also held there, and no test of messages or signals did: a message past 32
bits comes whole, to a receiver that waits and through the mailbox.
`tests/test_ipc.py`, `test_a_message_past_32_bits_crosses_whole`, does now. That
a call a signal cut short gives `E_INTR` is held by ten tests of signals. That
a panic ends a program with `RUST_PANIC` was held for that file's `abort`, and
`test_a_panic_in_linked_rust_ends_the_program` holds `lib/tryst-rust.s`'s. That
every error has words of its own (`tests/test_tryst_programs.py`) was a
comparison with the Rust `io.rs`, and now reads `tryst/trystd/error.tst` alone.
