# 2026-12-26 · Copies outside the kernel lock (#234)

The third step of splitting the kernel lock
(docs/superpowers/specs/2026-12-26-kernel-lock-split-design.md, A3),
and the first that lets two harts do kernel work at once.

`copyin` and `copyout` made every copy under the one kernel lock, and
copies were about half of big4's held time. A copy of more than
`COPY_UNLOCKED` trytes now checks both ranges whole under the lock (the
check may grow a stack, which takes pages), pins the client thread
(`PCB_PINNED`), gives the lock, copies, takes the lock again, counting
the wait into the thread's lock ticks as a trap does, and unpins. A
shorter copy stays as it was.

**Why the client's pages stay.** TRACED through the kernel, 2026-12-26:
only the server thread holding the call can `reply` or `pass` it
(`client_of`), and it is copying; a signal never cuts a held call short
(`signal.tst`, `interruptible` leaves out `ST_REPLY`); a stop only marks
it; the server's own end answers its calls only from its burial, after
it has left the kernel. A kill is the one way left: `thread::end` now
leaves a pinned thread where it is, and the unpin readies it if its
process was killed, so it ends after the copy. Until then it counts in
`PCB_THREADS`, so its space is not freed; `wait::release` asserts, in a
checked build, that no pinned thread ends. Pages, once mapped, stay
while their process lives (windows are made once, the heap never
shrinks, nothing unmaps), so the copy's walk, which never grows, finds
every page the check did, and a checked build asserts it.

**The threshold, MEASURED.** Steps cannot set it: `tmove` is one step at
any length. Under `--threads` on the laptop (one hart, detrytus
a193b20, the hold probe of 5fc1096, held microseconds per copyout,
median of five runs of 400, 2026-12-26), the copy under the lock held
it 9.46 µs at 27 trytes, 9.97 at 243, 10.95 at 729, 13.86 at 2,187 and
18.36 at 4,374, about 9.40 plus 2.05 ns a tryte; made without it, 10.4
to 10.7 µs at every size. They cross near 570 trytes, which is
`COPY_UNLOCKED`. It was measured on one host only; the crossing
follows the ratio of `tmove`'s speed to a step's, and may sit elsewhere
on another.

**A hold point, always built in.** `copy_hold` (kernel/data.s) is a
count the unlocked copy spins after it gives the lock: 0, two
instructions a long copy, except in tests, which set it with
`kernel_with` to put another hart's work inside the window (the killed
client test). It is not left to a debug build, so the window the tests
exercise is the one that ships.

**What it costs.** Filled in from the measurements below before review.
