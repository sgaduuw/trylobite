# 2026-12-03 · receive takes no queued call of a stopped process

[A stop tells the held calls'
servers](2026-12-03-a-stop-tells-the-held-calls-servers.md) ended a
stopped process's held calls, but not one it had made and no server had
taken yet (ST_CALL). The review reproduced it: a job's second thread
queued a getc behind its first thread's long write, Ctrl-Z stopped the
job, and consd then took the getc and handed it the q typed with the
key, while the stopped job still owned the console (init, as the shell,
got r and s). A thread running on another hart can also enter a call
after `stop()` and before it parks.

- **Design B (Dax's ruling, owner-approved): `receive` never takes a
  queued call of a halted process**, one stopped or held
  (`signal::halted`, shared with `rk_signal`, `unpark`, `cont` and the
  process report). The test is in `first_caller`, so the bounded walk
  and the fallback lap both make it. The call stays queued, whole, and
  `unpark` wakes the server of each queued call when the process goes
  on. No new `E_INTR` anywhere, and `stop()`, `mark_held` and
  `should_answer` are unchanged.
- **Rejected: ending a stopped process's queued calls with `E_INTR`**
  (the review's patch). It would give `E_INTR` to calls to every
  server, and the file server's disk calls and the IP server's start do
  not call again: `kill -STOP` and `-CONT` of fsd could turn a queued
  block write into `E_IO`. Its late-entry check also rested on
  `PCB_SIGNOTE`, which `renote` can clear.
- **The held half is equivalent.** A held process has never run, so it
  has no call queued; `halted` covers it so that one predicate serves
  every use.
- **Cost, measured** (`make benchmark`, deterministic): 427,066,826
  steps before, 430,011,500 after, +0.69%, with no process stopped. It
  is the test on each caller `receive` finds, not the idle lap the
  ruling foresaw: read with full-word loads it was +0.82%; the stop and
  held words are now read as the small numbers they are, and taking the
  test out of the walk's loop saved only 16,000 steps more, so it stays
  in. While a stopped caller waits, `PCB_CALLERS` counts it, and an idle
  `receive` walks its calling slots and the whole table before it
  sleeps.
- **Two coupled rules keep consd's Ctrl-Z safe** (owner's note): the
  kernel gives `NOTE_INTR` before every other notice, and consd ends its
  pass over the input after a key that signalled. Either alone lets the
  input typed with the key reach the stopped reader (6 of 6 runs each:
  [piped and consd answer a held caller's
  signal](2026-12-03-piped-and-consd-answer-a-held-callers-signal.md),
  [A stop tells the held calls'
  servers](2026-12-03-a-stop-tells-the-held-calls-servers.md)). Change
  neither without the other.

**Tests**: `tests/test_ipc.py` gains six (a stopped caller's call waits
whole for `SIGCONT`; `receive` passes over it to others; `SIGCONT` wakes
a server asleep with only that caller; the server ending fails the call
once; `SIGKILL` leaves no call behind; a caught signal cuts the queued
call short and it is made once after `SIGCONT`); the first three were
red before, the last three are guards that cannot be. In
`tests/test_server_intr.py`, the review's reproduction, with a guard
that reads the reader thread's record at the key (`ST_CALL` to the
console server), and the job continued in the foreground and in the
background; all three red before. Mutants: no `halted` test in
`first_caller` fails six of them, no wake in `unpark` fails the wake
test, and the held half alone survives, being equivalent.
