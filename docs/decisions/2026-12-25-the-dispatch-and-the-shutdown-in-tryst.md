# 2026-12-25 · The dispatch and the shutdown in Tryst (#214)

The last part of the kernel to become Tryst, after [memory, spawning and
users](2026-12-25-memory-spawning-and-users-in-tryst.md): `syscall.rs`, `down.rs`
and what only they still used (`console.rs`, `kdata.rs`, `mem.rs`, `proc.rs`) are
gone. What a process sees is as it was, but for one number (below). The kernel is Tryst now, but for its assembly
and the entropy pool.

**The entropy pool stays Rust.** It stands on ChaCha20 and SHA-256 from the
RustCrypto crates, which others have reviewed; writing our own in Tryst would trade
that for nothing. `random.rs` keeps what it needs of `word.rs`. Two
calls cross, both from the Tryst: `rk_random_event` and `rk_random_u32`.
Neither passes a negative number, the one thing the two languages hold differently.

**The dispatch is one `match`.** The Rust had a table of 71 functions, one per call,
most of which passed the record on to the Tryst and stored what came back. Now each
call is an arm that names its module's routine. The compiler makes a jump table of it,
as the Rust's was. Four things a routine can do with the caller are in one place:
give a value, which `run` stores; block, in which case it stores its own; yield; and
end.

**`putc` takes a whole word.** The Rust cut its argument to 32 bits, so 2^32 + 65
printed an `A`. No code point is that large, and the Tryst passes it on as it is; the
console shows nothing for it.

**`puts` went to `console`**, beside `conout`, which reads a program's memory the same
way. The clock calls stay with the dispatch: they are a few lines each, and nothing
else uses them.

**No Rust calls Tryst any more.** The entries that were there only for that are gone,
and the check of the kernel's stack starts from the Tryst's `on_syscall`. The deepest
chain ends in the entropy pool, as before.

**The rules were tested before the port.** The Rust was broken in 92 ways, one at
a time, and the Tryst in 144, each of the 67 calls' arms among them. What a program can
see now has a test, on both kernels. The new ones ask that:

- a number that is no call is refused, below 0, past the last, and in each hole;
- a call that would sleep with a signal already there is cut short, not slept through;
- `clock` never gives a million microseconds, and `stepclock` moves the boot time by
  the seconds it moved the clock's;
- `exit` says a code of any size, and `puts` crosses pages and stops where nothing is;
- a stage of the shutdown waits for nobody who has ended, a program whose parent is
  gone goes in the first round, and init's own programs get all of the second;
- the machine stays on while one server holds another's call, and while a program,
  not a server, sleeps in `receive`.

One of the 144 goes unnoticed: looking for a waiting signal when there is none, which
`interrupt_sleeper` checks again. In the shutdown the Rust passed over threads, and
the Tryst does not ask: a thread's record says it runs no program file.

**Measured** on one hart, in steps, a call's over 1,000 of them:

| | Rust | Tryst |
| --- | ---: | ---: |
| `make benchmark` | 76,565,233 | 76,185,342 |
| a number that is no call, 99 | 143 | 133 |
| putc | 175 | 163 |
| yield | 366 | 352 |
| getpid | 183 | 152 |
| gettid | 159 | 144 |
| hart | 148 | 139 |
| puts, one character | 266 | 235 |
| puts, forty | 950 | 917 |
| clock | 228 | 155 |
| monotonic | 152 | 146 |
| stepclock, refused | 181 | 171 |
| random | 1,771 | 1,770 |
| send, refused | 195 | 175 |
| getcred | 341 | 320 |
| sigmask | 281 | 260 |
| orphaned | 3,996 | 3,976 |
| spawn, exit and wait | 17,366 | 17,149 |
| kernel code, trytes | 36,794 | 33,737 |

Every call goes through the dispatch, so every call got cheaper, and the benchmark
with them, by 0.5%. The deepest chain of calls takes 1,440 trytes of 2,180, 3 more than
before.
