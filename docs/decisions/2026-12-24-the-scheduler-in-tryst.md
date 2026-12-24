# 2026-12-24 · The scheduler in Tryst, and a Tryst section in the kernel (#214)

The first module of the kernel's Rust to become Tryst. `tryst/kernel` is
built as a section under `k$` (`tools/kernel.py --tryst`), and
`kernel/rust/trykern/src/sched.rs` is gone. What a process sees is as it
was. The rest follows a module at a time
([the plan](../superpowers/plans/2026-12-24-tryst-kernel.md)).

**What crosses between the two is a record's address or a number from 0 to
2^31 - 1.** A Rust word is an `i64`, two registers, and a Tryst word one; the
Rust takes an `i32` as its unsigned value; and Tryst's `false` is -1, which
the Rust reads as true. So a time does not cross: `k$sleeps` and `k$alarmed`
take the record and read the time where the Rust has just stored it.

**The build checks the kernel's stack.** It lies above the
kernel's data, on the same page, so a chain of calls too deep would write
over the data and no fault would say so. The build promises it 2,187 trytes
and no more (`KSTACK_ROOM`), and the check holds it to those. `tools/stack.py`, the servers'
walk moved out of `tools/server.py`, now reads jump tables and `detrytus
ll`'s output, and `tools/kernel.py` walks both languages as one graph. What it
cannot count it refuses: a stack pointer moved in a way it does not know, and
assembly that compiled code calls and that calls compiled code back, or takes
more stack than the one frame the budget leaves it. It does not see an address
handed from one to the other and called there. A ring
of calls must be named with how often it can go round. There is one: a
signal that stops a process sends its parent SIGCHLD, which stops nobody.
The deepest chain takes 1,437 trytes of 2,180, as before the port.

**The rules were tested before the port.** Each of 49 rules of `sched.rs` was
broken in turn. Tests noticed 32, and nine more have one now: a sleep that
ends just short of +H27, the sleepers' list holding each slot once (two),
an ended child beside an armed device, and a call, a reply, a futex, a join
and a stop that each alone make a deadlock. The other eight no program can
see:

- `nready` was counted in three places and read nowhere but to count, so it
  is gone.
- A queued process that is not ready: `pick` passes one over, `enqueue`
  leaves a queued one where it is, and `unlist` takes one off the queue. A
  kernel that hung in any of those three ran 431 tests of threads, signals,
  kills, stops and calls without reaching one. Everything that changes
  another process's state does so to one that sleeps or has ended. The checks
  stay: they are cheap, and a freed slot that ran would be hard to find.

The Tryst was then broken the same way, and two breaks more got a test:
an alarm a thread sets must signal its process, and each sleeper woken must
ring a hart. One is left that no program can see: `k$alarmed` could as well
read the time from the call's own registers, where it still is.

**`FSD_CHECKS=1` builds this section with its debug asserts too**: that a
record's address is one, that a process number is in range, that neither list
outgrows its table. CI's `fsd-checks` job runs the kernel's tests on it.

**Measured** on one hart, with detrytus e096a4c, in steps:

| | Rust | Tryst |
| --- | ---: | ---: |
| `make benchmark` | 153,872,461 | 149,474,844 |
| yield, alone | 411 | 362 |
| sleep, and its wake | 943 | 826 |
| call and reply | 1,463 | 1,291 |
| spawn, exit and wait | 22,382 | 22,214 |
| alarm | 276 | 294 |
| kernel code, trytes | 44,396 | 43,382 |

An alarm costs more because putting a process on the sleepers' list is now
a call from the Rust, which had it inline. It comes back when `alarm` itself
is Tryst.
