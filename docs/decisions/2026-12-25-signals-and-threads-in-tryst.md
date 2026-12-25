# 2026-12-25 · Signals and threads in Tryst (#214)

The fifth part of the kernel to become Tryst, after [messages and
descriptors](2026-12-25-messages-and-descriptors-in-tryst.md): `signal.rs` and
`thread.rs` are gone, and `tryst/kernel` has a module for each. They moved
together, as a signal can end a process and a thread that ends gives up its
signals. What a process sees is as it was, but for one thing: `futex` reads each
tryte of its word as a byte, as its comment always said. In the Rust the compiler
took a tryte to be a byte already and left the masking out, so a word holding
anything else was compared by its whole trytes.

**The signals' side of the boundary is gone.** Messages and jobs asked the Rust to
post a signal and whether a held call should be answered; both are now calls
within the Tryst. What the Tryst still asks of the Rust is whether one user may
signal another (`cred.rs`), and a record for a new thread, with its address space
(`mm.rs`). The Rust starts and releases processes, so it says when one ends or a
thread is to be buried, and what a child inherits. It also asks for a signal as
the machine goes down, for SIGFPE, and to wake a thread that went to sleep with a
signal waiting.

**One walk over the threads.** The Rust visited a process's threads by handing a
closure to a function. Tryst has no closures, so `thread::after` gives the next
one, in a ring that begins and ends with the process itself, and a process without
threads costs no walk.

**Some of the Rust was not needed.** Breaking it showed lines that changed
nothing, and the Tryst leaves them out: saying again that SIGKILL ends and SIGSTOP
stops, when nothing can change what they do; a second way to send a signal for one
that a thread gave up, when sending it again does the same; what a killed process's
registers say, which `end` has recorded elsewhere; forgetting that a stop was not
yet reported, when `waitpid` looks first at whether the process is stopped.

**`FUTEX_WAIT_WORD` came along.** It was [added to the
Rust](2026-12-25-a-futex-on-a-whole-word.md) while this was being ported, and does
the same here.

**A child starts with the mask of its parent's first thread**, whichever thread
spawned it. The Rust did so, and the port keeps it. POSIX would take the caller's.

**The port found a bug in the compiler.** `logd`, sent many SIGTERMs, jumped to
address 0. A function with a frame pointer gave its stack back and then read its
return address from there, and a signal between the two put its frame over it. The
Rust kernel could do the same to any program; the port only moved the moment at
which a timer came. It is fixed in detrytus (sgaduuw/detrytus#240), and the kernel's
code grew by about 470 trytes for it. All programs grew by 1.3% together, and `less`,
which had filled its page to the last tryte, takes one more.

**The rules were tested before the port.** The Rust was broken in 261 ways, one at a
time, and the Tryst then in 253. What no test noticed and a program can see has a
test now, among them: what a mask may hold, what a stop and a continue throw away,
what a frame holds and which one is refused, that a signal which waits goes to the
handler it gets meanwhile, that a futex wakes only what sleeps there in its own
process, that a thread of another process cannot be joined, and that a thread in a
slot below its process's ends with it. No program can see the rest, or only by a
moment no test can choose:

- What only saves work: looking whether a process is halted before going through its
  threads, whether it has threads at all, and whether a thread waits before asking
  whether a signal may wake it. Parking a thread at the signal that stops its
  process, as its next look parks it anyway. Setting a thread's note again after a
  handler's frame is made or a stop ends: left out, it costs a look at the next
  return.
- What cannot happen: a signal for a process that still loads, which catches
  nothing yet; one for a process that ends, whose threads go first; an ignored one
  still waiting, as ignoring it throws it away; and a slot below 1 in a ring of
  threads, unless init is gone.
- What is written in a record nobody reads again.
- What needs two harts at one moment: two signals given up at once, a signal for
  a thread that another hart is just putting to sleep, and a thread started just as
  another hart stops its process, which its note parks. The kernel lock orders
  them, and the code for each was read, not run.

**Measured** on one hart, in steps, a call's over 1,000 of them, both kernels built
by the compiler with its fix:

| | Rust | Tryst |
| --- | ---: | ---: |
| `make benchmark` | 140,766,413 | 140,618,774 |
| gettid | 169 | 159 |
| sigaction | 372 | 297 |
| sigmask, blocking | 296 | 281 |
| sigmask, refused | 190 | 194 |
| a division by zero, caught, and its return | 10,692 | 1,701 |
| sigreturn, refused | 189 | 202 |
| kill, a signal that does nothing | 432 | 389 |
| kill, a stop and a continue | 3,501 | 3,334 |
| futex, the word has changed | 585 | 402 |
| futex, waking nobody | 5,786 | 2,465 |
| join, refused | 249 | 189 |
| a thread, its end and join | 10,118 | 9,798 |
| spawn, exit and wait | 18,263 | 18,180 |
| kernel code, trytes | 43,292 | 42,413 |

getpid costs what it did, and the deepest chain of calls is still 1,437 trytes of
2,180.
