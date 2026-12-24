# 2026-12-03 · A stopped process's threads keep their note

`renote` recomputed a thread's `PCB_SIGNOTE` from its signals alone, and
`resume` looks at that note only. A thread in user mode on another hart
when its process stopped could clear its own note in the kernel before
it parked, by `sigmask` or `sigreturn`, or start a thread, which began
with a note of its own computed the same way (`inherit_thread`), and run
on while the process was stopped. Sherlock reproduced all three on three
harts at 7477810 and at 2800ffc; on one hart the stop always finds the
process off the hart, and it parks as it resumes.

- **`renote` keeps the note set while the process is halted**
  (`signal::halted(t.space()) || waits_for(t)`), so `resume` parks the
  thread (`rk_signal`) whatever call it made. The other writers of the
  note were checked (Sherlock): `post`, `stop` and `jobs::join` only set
  it, `rk_signal` clears it only for an ending process or after its own
  stopped-or-held test, `deliver` renotes on the running path, and
  `unpark` returns early while the process is halted.
- **docs/kernel.md's Job control was already right** in saying a thread
  on another hart stops within a timer slice; it is now true by every
  route.
- **Not in this change**: Sherlock's side finding that on one hart
  `resume` re-arms the timer on every return to user mode, so a process
  that makes a call more than once a slice is never preempted
  (2026-11-21, "A timer slice starts when a process is resumed"). It is
  Dax's to rule on.

**Tests**: `tests/test_stopped_threads.py` (Sherlock's), one hart and
three: a program stopped while it calls `sigmask`, `sigreturn` or starts
a thread runs no user code while stopped, by its user-mode ticks
(`PI_CPU`), not by calls, which a stopped process may now leave queued.
The three-hart cases were red at 2800ffc and are green with the fix.
