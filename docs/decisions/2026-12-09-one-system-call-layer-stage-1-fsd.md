# 2026-12-09 · One system-call layer, stage 1: fsd (#241)

Rust made its system calls through three copies of an i32 stub (trystd's
`sys`, fsd's `fs_sys`, ipd's `ip_sys`), and each cut every argument to
32 bits: fsd answered an lseek of 2^31 as -2^31. Shape A of the issue's
design, owner's decisions in the plan
(`docs/superpowers/plans/2026-12-09-trysys.md`):

- **Words through memory.** `lib/rust-sys.s`'s `syscall` loads a0 to a5
  from six words at `tp`, makes the call and stores a0 to a5 back;
  `crates/trysys` stores and loads them with the word builtins. No limb
  surgery in assembly, which detrytus #112 could never remove.
- **One file, a copy each.** `.include` pastes into one symbol table,
  so `tools/server.py` puts the file ahead of the translation of a
  server whose crates include trysys and prefixes it with the rest
  (`fs$syscall`). No label may be `sys`, or the prefixing rewrites the
  instruction. ipd keeps its own `ip$abort` until it takes trysys.
- **E_INTR is called again, in servers too.** fsd never gets it today:
  the kernel cuts a wait short only for a caught signal, fsd catches
  none, diskd ignores `NOTE_INTR`, and `reply` never waits. Were it to
  come, calling again is right, since `E_INTR` means nothing happened.
  The retry reads the words again, so it holds only while no handler
  calls through the same words: a handler shares `tp` with the call it
  cut short. trystd's handler does call (sigreturn), so its signal
  entry must give the handler six words of its own (Granny, plan stage
  2; `tests/test_rust_sys.py` pins it as a strict xfail).
- **A panic exits with `RUST_PANIC` (101)** in servers as in programs;
  fsd exited with `E_IO`, which reads as a disk fault. `RUST_PANIC`
  moved to `include/layout.s`, which both now read.
- **A position stays a word.** With whole words, two seeks of
  `Word::MAX` reach past a word, which no answer can carry, and a write
  there ended fsd (tryfs's `Word::new` aborts); at the base it took about
  1,800 seeks of 2^31 - 1. lseek now refuses such a position, `E_INVAL`.
- **Declared over `Word`.** trysys declares `detrytus.lw` and `sw` over
  `Word`, `repr(transparent)` over the `i64` they take, so the LLVM
  signature is the same and the callers need no conversion. It is not
  what keeps the crate off the baseline: the checker never counts items
  in `extern` blocks, so `i64` there would count nothing either.
- **fsd's adapters stay i64** (`sys::call`, `more`, `exit`) until fsd's
  own move to trynum, so its call sites did not change.
- **Numbers** against a9d6e11: `make benchmark` 191,028,728 to
  191,909,337 steps (+0.46%); fsd 87,354 to 87,867 trytes from `V_USER`,
  706 under its five pages; ipd and every program unchanged. `call`'s
  argument loop, left a loop at opt-level z, first cost +0.98%: written
  out, the stores halved it for 66 trytes.
