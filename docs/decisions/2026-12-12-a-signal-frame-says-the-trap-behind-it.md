# 2026-12-12 · A signal frame says the trap behind it (#263)

The frame a caught signal pushes (docs/kernel.md, Signals) gains two
words where the coprocessor's bank was: `SF_CAUSE` and `SF_TVAL`. For a
fault that is a signal (SIGFPE now; SIGSEGV or SIGILL later) they are
the trap's `stcause` and `stval`, which `signal::fault` reads from the
CSRs (`word::trap`), not from `rk_fault`'s arguments: an `i64` from
assembly would arrive as two limbs, and an instruction word does not fit
the `i32`. For a signal sent they are 0 and 0. trystd's `signal::trap()`
gives them to a Rust handler as `Option<Trap>`, `None` for a signal sent
and outside a handler, without changing `Handler::Catch(fn(i32))` (#223
owns that type): `run` records each thread's frame by thread number
while its handler runs, a nested handler's standing for the outer's.

- **The console's fault line names `tval` per cause.** detrytus isa.md
  8.5 lists causes, not what `tval` holds; the rest of isa.md and the
  emulator at a633d02 say: the instruction word for cause 1 (0 for a
  privileged instruction, privileged.rs) and cause 10 (7.1), and an
  address for 2, 3, 6, 7, 8 (9.6), 5 and 9 (the `brk` or the stepped
  instruction's `pc`, hart.rs). So causes 1 and 10 say
  `instruction <tval>`, the rest `at address <tval>` as before.
- **Tests, red before the kernel side:** the caught SIGFPE frame holds
  cause 10 and the word at `SF_PC`; a SIGUSR1 sent holds 0 and 0; the
  fault line for a division names the `div`'s word, which the child
  sends first; and a Rust handler's `trap()` matches the line for the
  same division left uncaught. The tests that matched "cause 10 " in the
  line now parse it (`tests/kernel.py`, `faults`).
- **Kernel code:** 43,862 to 43,961 trytes (+99); each frame is 6
  trytes longer than after the removal, 18 shorter than before it.
