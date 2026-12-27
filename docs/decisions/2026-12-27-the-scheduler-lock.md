# 2026-12-27 · The scheduler's lock (#234)

The third step of phase B of splitting the kernel lock
(docs/superpowers/specs/2026-12-26-kernel-lock-split-design.md, B3).
`SCHED` (rank 9^7, between `P[x]` and `PAGES`) guards the run queue,
the sleepers' list, `sleepers` and `next_wake`, the load averages, and
the idle harts' list with `leaving`. It is taken at every writer, as if
`K` were gone, and a build with checks asserts in each of those words'
setters that the writer holds it. `K` still makes the kernel correct.

**One hold from the empty test to the idle list.** `pick` pops under
`SCHED`, gives it, and only then tests the record's state, which is not
`SCHED`'s. With the queue empty it returns still holding `SCHED`:
`stuck` asserts it holds it, and `idle` (kernel/sched.s) puts the hart
on the list and reads the timer's time in that hold, then gives it
before `wfi`. Waking, the hart takes itself off the list under `SCHED`
right after `K`, before its counters' window and the hot-plug and device
work, so a wait for `SCHED` there is charged to no process (design 5.1,
5.4).

**`wake_sleepers` one at a time.** Collect, then act (design section
6): under `SCHED` it finds one sleeper whose time has come, gives the
lock, rings or readies that one (readying takes `SCHED` itself, and
once B4 and B6 land ringing and readying take `P[q]` and `PROC`, which
come before it), then scans again from the start. Only the pass that
finds none due sets `sleepers` and `next_wake`. One at a time needs no
room for what it collects: 243 numbers would take a third of a kernel
stack (729 words), and a table a hart would be a boot page more. The price is
a scan more for each due sleeper, and most often there is one.

**What is still read without the lock.** `wake_one` looks at `nidle`
and `nrun` without `SCHED` and takes it only to ring, so most resumes
take no lock: what this hart queued, it queued under `SCHED`, and a
hart that went idle before that did so in a hold of its own (REASONED).
`pick`'s `leaving`, `info`'s load averages and `resume`'s `next_wake`
are read without it too. Two of those need more once `K` is gone, both
recorded for C2 in the design: `resume`'s two words can tear, so it
reads high, low, high; and an unplug that lands between `pick`'s look
at `leaving` and `idle`'s insert is never rung, so `leaving` is tested
again inside the hold.

**`stuck`'s rule waits for C2.** The design has a hart decide only when
every other is on the idle list (5.4). Under `K` its table walk for
`ST_RUNNING` is a sound stand-in, and the rule would change behaviour
that nothing can yet test. Planning it found a gap: a hart that answers
"wait" for one that is only leaving is never rung, as `hart_leave`
rings only while something is queued. Both land in C2, recorded in the
design's 5.4.

**Cost.** MEASURED, laptop, detrytus eaed8c1, 2026-12-27: `make
benchmark` takes 81,894,329 steps against main's 79,923,340, 2.47%
more. A call through `receive_steps` (tests/test_ipc.py) costs 1,849
steps against main's 1,583, and 2,370 against 1,882 with checks. In the
plain build that is some four takes and gives a round, an enqueue and a
pick on each side, at about 55 steps a pair, most of it the three calls
from `sched::take` to `ltake`; with checks each pair costs about twice
that. That moved the receive walk's bound to 3,000, between B3's 2,370
with checks and the 4,007 a walk that came back costs without them.
At 3 harts the shell's `wc`, `head` and `touch` of
tests/test_tryst_programs.py take 22,230,419 steps against main's
20,830,646, 6.7% more, and 25,501,211 against 22,804,326 with checks,
11.8%: every take lengthens `K`'s holds, which the other harts wait
for. That test's budget is now 35,000,000, and
tests/test_mandel.py's Ctrl-C lands at 16,000,000 steps, not
12,000,000, where B3's checked build at 3 harts had not begun the
picture it is meant to stop. Cutting the layers is a change to `lock::take` for every lock,
left for when phase C's gains call for it.

**Checks.** The suite with checks runs at 1 and 3 harts. Each take
dropped in turn (`enqueue`, `unlist`, `sleeps_until`, `sample_load`,
`down_waits`, `wake_one`, `ask_to_leave`, `start`, `pick`'s pop) fails
it: from 18 to 606 of 660 tests in the scheduler's files. A new test
keeps the sleepers' list whole when a pass drops a stale entry before
the due one it finds (red against a pass that forgets the shortened
count). One mutant survives, a pass that acts on one due sleeper and
stops: the rest wake at the next pass, which a `next_wake` left in the
past brings at once (REASONED), so it moves when they wake by a trap,
which no bound pins. The writes from kernel/sched.s and kernel/harts.s
(`idle`'s list, `hart_leave`'s `leaving`) cannot assert.
