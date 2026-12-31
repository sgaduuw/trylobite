# 2026-12-31 · `primes`, and the last Rust program goes

`bin/rthreads` is now `bin/primes`, in Tryst: the R was for Rust, and
counting primes is what it does. `/bin` and `/sbin` have no Rust program
any more. The crates the Rust ones used stay for the kernel's Rust part,
the cryptography and the test programs (`tests/*.rs`); the tests that
needed some Rust program to build take `tests/rclone.rs`.

**The threads share no total.** `rthreads` kept one behind a `Mutex`, to
show one. A thread's count is what it ends with, which `join` gives, so
nothing is left to lock; only the harts seen are shared, an `AtomicWord`
each. `tests/tstthreads.tst` tests Tryst's locks.

**Small stacks, 162 words.** They are a static, so they are in the file:
with 600 words each the program was 19,581 trytes.

Counting the primes below 20,000 in two threads (measured, steps less
the boot's, detrytus 7565ec0):

| | `rthreads` | `primes` |
|---|---:|---:|
| One hart | 2,624,254 | 1,781,991 |
| Three harts | 1,279,674 | 853,987 |
| The program, trytes | 11,376 | 7,755 |
