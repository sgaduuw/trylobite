# 2026-12-25 · A futex on a whole word (#234)

The first piece of threads for the Tryst servers. The kernel already has
threads, `join` and `futex`, which the Rust servers use through trystd's
`Mutex` and `Condvar`. A Tryst lock can't use that futex as it stands.

**The futex waited on a u32.** `FUTEX_WAIT` reads the four trytes at its
address as Rust lays out a `u32`, low byte first, and sleeps while they
hold `value`. Tryst's atomic is `AtomicWord`: one word, three trytes,
compared and swapped whole. A four-tryte view of it reads one tryte of the
next word. A lock could still wait that way, because for states 0 to 2
only the low tryte is set, but only with a zero word after each lock, and
only while every state stays below a tryte. Tryst's stage 2 design left
this open as "whether a lock on an AtomicWord needs a word futex
operation".

**`FUTEX_WAIT_WORD` (op 2) waits on the word itself.** It sleeps while the
aligned word at the address is `value`, compared whole, and answers
`E_AGAIN` at once if it is not. An address that is not a word's (not a
multiple of 3), or one the process doesn't have, is `E_FAULT`, as the
kernel answers for an unaligned word elsewhere. `FUTEX_WAKE` is unchanged:
it finds waiters by the address they wait at, so it wakes either kind.

**In the Rust kernel, now.** `thread.rs` is still Rust while the kernel
moves to Tryst a module at a time. The change is one function and one
branch, and it moves with the module when that is ported.

**Tests.** The value and the word agree in their low 32 bits and differ
above them, each way round, so neither a compare nor a load that cut the
word to a u32 passes. A waiter on a word sleeps until woken. A word at
either unaligned offset, or one the process doesn't have, is `E_FAULT`;
an unaligned word that reached the load would trap in the kernel. Each
test was seen to fail against a mutant: a truncating compare, a truncating
load, no alignment check, a check of one residue only, and the u32 load
used for word waits.

Next: trystd's `sync` and `thread` for Tryst, a lock on an `AtomicWord`
that waits here, and threads started at a fixed-name `prog$thread(arg)`.
