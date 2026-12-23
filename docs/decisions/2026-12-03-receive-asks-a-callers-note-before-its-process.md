# 2026-12-03 · receive asks a caller's note before its process

`receive`'s test for a halted caller (2026-12-03, receive takes no
queued call of a stopped process) cost the benchmark 0.69% with no
process stopped: `c.space()` and two loads for every caller found. The
owner chose a cheaper filter: the caller's own `PCB_SIGNOTE`, one small
load, and `halted` only when it is set.

- **The invariant it rests on**: while a process is halted, each of its
  threads waiting in a call (`ST_CALL`) has its note set. `stop()` sets
  the note of every live thread as it sets `PCB_STOP`, and `jobs::join`
  sets it with `PCB_HELD`. Nothing clears it before the process goes on:
  `renote` keeps it set while halted ([A stopped process's threads keep
  their
  note](2026-12-03-a-stopped-processs-threads-keep-their-note.md)), and
  its callers either act on the running thread or a new one (`sigmask`,
  `sigreturn`, `deliver`, `inherit_thread`) or return early while halted
  (`unpark`); `rk_signal` acts only on the thread resuming, clearing the
  note after its own halted test or for an ending process, and
  `thread::end` has already taken an ending process's queued threads out
  of their calls, while trap entry ends a killed thread before any call
  it makes; `post` only sets it. A thread that enters a call on another
  hart after the stop had the note from `stop()` and cannot clear it on
  the way. This needs the `renote` fix of [A stopped process's threads
  keep their
  note](2026-12-03-a-stopped-processs-threads-keep-their-note.md): a
  thread started while stopped began with no note before it.
- **A note set does not mean halted**: a caught signal sets the note of
  each thread that lets it in and wakes one, so another may stay queued
  with its note set and its process running. `receive` asks `halted`
  then, and takes the call.
- **Cost**: `make benchmark` 427,916,719 steps, against 427,066,826
  before the queued-call change (+0.20%) and 430,011,500 with `halted`
  alone (+0.69%). The `renote` fix alone costs 244 steps.

**Tests**: the queued-call tests already kill a `stop()` that leaves a
queued thread's note clear (tests 1 to 4 of `tests/test_ipc.py`' stopped
callers and the three queued-read console tests), and one that clears
every thread's note fails 25. `test_a_running_callers_queued_call_is_
taken_with_its_note_set` pins the second point: with the note as the
whole test, its second call is never taken.
