# 2026-12-26 · Ring an idle hart as the lock goes (#234)

Until now `Proc::ready` rang a waiting hart's doorbell for every process
it made ready (2026-11-20, several harts under one kernel lock). Most of
those wake-ups were wasted: the hart that made a process ready usually ran
it next, as a caller that blocks lets its hart run the server it called.
The rung hart woke, waited for the lock the other hart held, found the
run queue empty and went back to `wfi`. On coruscant under httpbench at
6 harts, half of all idle wake-ups found nothing, and those took 7 to 12%
of the time the kernel lock was held (measured 2026-12-26, hold-time
diagnostic in #234).

**The ring moves to the hand-off.** `resume` calls `harts::wake_one` just
before it gives the lock to go back to user mode, and `wake_one` rings
only if a process is still queued and a hart waits. Every way back to user
mode passes there, a `reply` that goes on running the server and the
timer and device interrupts included, so nothing made ready under the lock
is missed; a hart that leaves rings as before. A woken hart that picks
work does the same as it resumes, so a queue of several wakes one hart
after another rather than all at once.

**What it changed.** Empty wake-ups at 3 harts fell from 21% to 5%
(small requests) and from 36% to 14% (big4). At 6 harts they fell only
from 46% to 42% and 51% to 47%, and httpbench throughput did not move at
any hart count. The empty wake-ups left are nearly all races lost: the
rung hart is beaten to the queued process by another hart already in the
kernel, about half the time the ringer itself, a server that rang after
`reply` and then took its client back when it blocked in `receive` (an
upper bound, from a counter that does not check it is the same process).
A reply that waits for the next call would end that half, at most 3 to 6%
of lock time at 6 harts; the other half needs the lock to be held less,
which is the lock split's.

`tests/test_proc_times.py` pins both sides: a call and its answer between
two processes on 3 harts leave the harts waiting for the lock under a
fifth of the time (a quarter before), and two children started one after
the other, with their parent spinning, still get a hart each. The chain,
several made ready in one hold and woken one hart after another, is
traced through the code but not tested: no test makes several ready in
one hold without also waking every idle hart on a sleeper's timer.
