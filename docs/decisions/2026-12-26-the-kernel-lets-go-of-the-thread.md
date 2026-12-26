# 2026-12-26 · The kernel lets go of the thread (#234)

The second step of splitting the kernel lock
(docs/superpowers/specs/2026-12-26-kernel-lock-split-design.md, A2).

Under one kernel lock, the hart that put a thread to sleep could read it
again afterwards, and could run the rest of a system call on the caller's
page table, because no other hart could touch either until the lock was
given. Once the lock is split, another hart may wake, run, end and bury
that thread, and free its tables, while this one is still in the kernel.
A2 removes both reads. Under the one lock nothing changes in behaviour.

**The outcome says what comes next.** A system call returns `RESUME`,
`BLOCKED` (it sleeps: `pick`), `RELEASE` (it ended: `release`, then
`pick`) or `YIELD` (`schedule`: requeue, then `pick`); the timer goes to
`schedule` as a yield does. `schedule` no longer reads the thread's state
to choose. `release` ends in `pick`, not `schedule`, since the record it
just buried may be claimed by another hart. A call that says it sleeps and
leaves the thread running would now lose it, so `syscall::blocks` asserts
it does not, while the lock still makes that read safe; B4 moves the check
inside the sleep, under the record's own lock.

**The kernel runs on its own page table.** `ktrap` switches to
`PTBR_BOOT` once it has saved the registers into the record, which is
kernel data mapped in every table, and before it calls anything or takes
the lock, and `resume` switches to the process's
table as the last step before it returns, after the retry branch, so a
retried call also runs on the kernel's table. The switches that `release`
and `idle` made are gone: they are always on it already. The kernel
reaches user memory only through the direct map (`mem.tst`). Every call
checks it is on `PTBR_BOOT` at `syscall_again`, which a retry passes too,
and panics if not: two instructions a call, as the lock checks of A1 are.

**What it costs.** At one hart, `make benchmark` takes 0.09% more steps
(77,707,191 on main, 77,775,582 here; 2026-12-26): the page-table switch
at each trap and the check at each call. httpbench on coruscant (seed 340,
7 rounds, main, this, main again) shows no change at 1, 3 or 6 harts
beyond the passes' spread.

**Moved to B4, against the spec.** The spec put "the signal check moves
inside the sleep" (5.2) in A2. It only matters once each record has its
own lock to check under, which B4 adds at every state change anyway; done
now it would be a refactor of the nine sleep sites with no lock to hold
and nothing to observe.
