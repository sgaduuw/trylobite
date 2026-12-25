# 2026-12-25 · Messages and descriptors in Tryst (#214)

The fourth part of the kernel to become Tryst, after [names, process info, jobs
and wait](2026-12-25-names-procinfo-jobs-and-wait-in-tryst.md): `ipc.rs` and
`desc.rs` are gone, and `tryst/kernel` has a module for each. They moved
together, as a read on a descriptor is a call and a reply frees descriptors.
What a process sees is as it was, but for one thing: a copy of fewer than 0
trytes is refused before its addresses are looked at, so it no longer grows the
server's stack.

**Few things cross.** The Rust still starts processes and ends threads, so it
asks for a child's descriptors, for what servers hear of a thread that ended,
whose call a process holds (`spawnw`), and for a copy between two processes. The
number it asks about may be any word of a program's, and a full word does not
cross whole, so the Rust checks its range first. A process with no parent is not
asked about at all, which spares a number that means none. The Tryst asks the
Rust's signals two things: whether a held call should be answered now, and to
wake a caller whose call was passed on while a signal waited for it.

**An `Option` costs some 30 steps.** Tryst returns one through memory. That is
nothing in most calls, but `send` to a full mailbox took 220 steps in the Rust
and 240 with `Proc.alive`. `Proc.lives` answers the same question yes or no, and
`send`, `call`, `pass` and `notify` ask that: 208.

**`receive` still repairs its own books.** A pair of bounds only saves it work:
when they are wrong it still serves every caller, more slowly and perhaps not in
turn. A count of callers or of flags that is too high only costs time; one that
is too low loses a call or a notice, as in the Rust. Tests hand it wrong bounds
on purpose, so no `debug_assert` guards those: the asserts are on what nothing
repairs, such as a count that would go below 0.

**Three tests of cost had gone blind.** They bound the steps of a receive that
should not walk the whole table, with room above what it took early in December.
The kernel is faster since, by enough that the walks fit under the bounds again.
The bounds are new, measured with each walk put back.

**A notification may outlive its sender.** `receive` drops a notification when
its sender ends, but only for a process that has received before, or is the
sender's parent. One that receives for the first time later can hear from a
process that is gone. The Rust did the same, and the port keeps it.

**The rules were tested before the port.** The Rust was broken in 195 ways, one
at a time, and the Tryst then in 210. What no test noticed and a program can see
has a test now: the order in which `receive` gives the notices that wait, the
last process and the last handle, that the caller served last has its next turn
last, that a held call is not received twice nor answered before it was
received, whose number a thread's call, notification and pass give, that a
stopped process's thread is not served, who hears of an end, that a thread's end
fails the call it held, what `recv` returns, that a copy across pages ends where
it should, that a number outside a table names nothing (not even one beside it,
where other words of the kernel's can look like a record), that a thread's alarm
ends with it, and what `dup2` closes and copies. No program can see the rest,
though the checked build stops on some:

- What only saves work: clearing the marks that say a notice, a held caller's
  signal, a flag or a reservation may wait, counting callers, flags and
  reservations down again, starting the low end of the slots `receive` walks
  anew when nobody waits, and copying within a page at once (but for a copy of 0
  trytes, which grows the stack only that way). Forgetting one costs a later
  walk that finds nothing.
- What only repairs a mistake of the kernel's own: keeping the bounds inside the
  table, and setting a wrong count of flags right.
- What is written in a record nobody reads again: notices to a process that has
  ended or is ending, and what was reserved in it. A new process starts from a
  record of zeros. The alarm of a thread that ended is not on this list: it
  would signal its process.
- The flags of a descriptor that is closed or free.
- Whether a reservation names the server's thread or its process: a call is held
  by the thread it was made to, so both sides always say the same.
- The order in which `dup2` counts the new name and uncounts the old.
- A call that does not block could give up the hart first.

**Measured** on one hart, in steps, a call's over 2,000 of them (100 are too
few: a timer tick more or less moves a short call by a tenth):

| | Rust | Tryst |
| --- | ---: | ---: |
| `make benchmark` | 148,844,778 | 139,623,643 |
| call and reply | 1,287 | 1,208 |
| a call, its server copying in 9 trytes | 1,725 | 1,559 |
| a call, its server copying out 9 trytes | 1,725 | 1,558 |
| a call, its server giving a descriptor, and `close` | 2,996 | 2,595 |
| ... reserving and filling it, and `close` | 3,602 | 3,130 |
| iocall and reply | 1,431 | 1,325 |
| dup2 | 548 | 376 |
| fdflags | 289 | 256 |
| close, nothing open | 281 | 252 |
| notify, and its receive | 1,788 | 1,680 |
| send to a receiver, and its receive | 909 | 884 |
| send, mailbox full | 220 | 208 |
| spawn, exit and wait | 20,626 | 18,246 |
| kernel code, trytes | 43,613 | 42,779 |

getpid, yield and sleep cost what they did, within three steps, and the deepest
chain of calls is still 1,437 trytes of 2,180.
