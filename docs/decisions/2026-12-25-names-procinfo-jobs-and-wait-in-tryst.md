# 2026-12-25 · Names, process info, jobs and wait in Tryst (#214)

The third part of the kernel to become Tryst, after
[harts, info, boot and devices](2026-12-25-harts-info-boot-and-devices-in-tryst.md):
`names.rs`, `procinfo.rs`, `jobs.rs` and `wait.rs` are gone, and
`tryst/kernel` has a module for each. What a process sees is as it was.

**`signal.tst` is a door to the Rust's signals.** Jobs and wait send signals,
let held processes go and ask who may signal whom, all of which `signal.rs` and
`cred.rs` do until they are Tryst too. The module gives those three functions
the types of the Tryst, so that nothing but its body changes then.

**The calls between the two languages now go round.** A signal can stop a
process, and that tells its parent with SIGCHLD, which is a signal. The build
refuses a kernel whose calls could go round for ever, so `tools/kernel.py`
says how often this can: twice, as SIGCHLD stops nobody.

**A call that can sleep says so with a 1.** `lookup`, `sleep`, `wait` and
`waitpid` return whether the caller blocks, and the Rust's table turns that
into what the stub expects. Everything else a call says is in the caller's
record, as before.

**A name is handed over with its 0.** `spawn` gives the Tryst the program's
path as the kernel has copied it, which always ends in a 0, so its length need
not cross.

**An alarm past +H27 may be handled a few ticks sooner than one at boot.** A
test sets the same alarm at both times and wanted the second never to be the
less late. In the Rust both handlers ran 4,845 ticks after their time. Now it
is 4,849 at boot and 4,844 past +H27, by where in the loop of yields the time
comes. The test allows a difference either way, as long as neither is early.

**Two more tests knew how slow the Rust was.** One tells whether init waited out
its three seconds by the steps of a run, most of which are its 300 `killpg`
calls, now 3,385 steps cheaper each. The wait is shorter by what they save, some
19%, and still over three seconds. The other knew who can still be ready at
`top`'s first screen, which now comes before the console server is done.

**The rules were tested before the port.** The Rust was broken in 179 ways,
one at a time. What no test noticed and a program can see has a test now:
above all what `waitpid` says of stops (each once, to one waiting thread, and
only to a caller that asked), who is in a process group (no thread, no ended
process), what a thread does for its process, and strings and buffers that end
with their page. No program can see the rest:

- The last tryte of a name, of a server or a process, is always 0, so
  comparing or copying it changes nothing.
- An alarm or a sleep at exactly the present tick, or one tick from it.
- `sleep` until a time gone by could give up the hart first.
- A process that is not held can be released.
- `wait` of a process that is not there: `E_NOPROC` and `E_NOCHILD` are the
  same number.
- Some checks stay although others cover them: that a thread waiting for a
  child is its parent's, that a child with a stop to tell is stopped, that a
  parent is a process before it is told of a stop, that a thread has no parent
  to lose, that a process being buried is not yet a zombie itself, and that a
  group is one before its members are sought.
- Once init has died, only its own children keep it as their parent. That
  those of others would keep theirs shows nowhere, as all are ending.
- What `proc` says of number `NPROC`: past the table there is what reads as a
  free slot.
- What `proc` says of a process that is both stopped and dying. It is dying
  only while a thread of it has yet to leave another hart.

The Tryst was then broken in 209 ways. Two breaks more got a test: a stop is
told to one of the threads that wait, and a number far outside the table is
nobody's. One more shows nowhere: an alarm for a time whose low word is 0
ringing a tick late.

**Measured** on one hart, in steps:

| | Rust | Tryst |
| --- | ---: | ---: |
| `make benchmark` | 149,208,712 | 148,993,431 |
| lookup, found | 686 | 503 |
| lookup, not found | 739 | 482 |
| register, a name it has | 4,933 | 4,488 |
| proc | 1,131 | 598 |
| name | 674 | 369 |
| sleep, and its wake | 815 | 832 |
| alarm | 301 | 297 |
| waitpid, no such child | 286 | 246 |
| kill, signal 0 | 305 | 264 |
| kill, caught or ignored | 444 | 419 |
| killpg, signal 0 | 7,464 | 4,079 |
| orphaned | 7,583 | 3,991 |
| setpgrp, its own | 239 | 209 |
| spawn, exit and wait | 22,277 | 20,614 |
| kernel code, trytes | 43,883 | 43,613 |

getpid, yield, getpgrp and a call with its reply cost what they did, within a
step, and the deepest chain of calls is still 1,437 trytes of 2,180.
