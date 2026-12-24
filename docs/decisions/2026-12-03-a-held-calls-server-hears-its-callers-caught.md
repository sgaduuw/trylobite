# 2026-12-03 · A held call's server hears its caller's caught signal

A caught signal cut short any blocking call but one a server had
received (`ST_REPLY`): the handler waited for the reply, which for a
pipe read, a socket accept or a TCP read may never come. The reason Signals
(2026-11-28) gave for not cutting such a call short, a stale reply
landing on the next call, still holds, and a worse one goes with it: part of the call
may have happened. Cut short with `E_INTR` while some of a write is in
a pipe, the call reports an error for something that happened, and
trystd's restart writes those trytes again. The owner's order is data
first, then signals that tell the truth, then speed; so the kernel
tells the server, and the server, which alone knows what the call did,
answers it (the held-signals investigation, 2026-12-03, option (a)).

- **`NOTE_INTR` (5), not `NOTE_SIGNAL`.** The IP server reads every
  `NOTE_SIGNAL` as "the network server has a frame", and a notify sent
  before the call would look like an interruption of it.
- **Marked in `post`, checked in `take_notice`.** When no thread can
  take a caught signal now, `tell_server` marks the first thread that
  lets it in and is `ST_REPLY` (`PCB_INTR`, tryte 168) and its server
  (`PCB_INTRS`, 171), and rouses the server. `receive` gives
  `NOTE_INTR` last of the notices, and only for a caller still held by
  that server with a signal its mask lets in, clearing each mark it
  passes. That check is what makes the stale-reply worry moot: a call
  answered first, a caller calling again (`ST_CALL`, which notices come
  before), or a signal another thread took, names nobody. A mark names
  at most once; a second signal while still held marks again, so a
  server that ignores the notice hears it once a signal.
- **Stopped or not.** A caught signal to a stopped process is told of,
  as the kernel already cuts short a stopped process's other waits; the
  thread parks on its way out of the reply and runs its handler after
  `SIGCONT`. Deferring to `SIGCONT` would need a hook in `unpark`, an
  easy one to forget.
- **A walk, not a per-server array.** A `PCB_SIGNALS`-style array of
  `NPROC` flags would cost 243 trytes in each of 243 records; the walk
  runs only after a signal finds a held thread.
- **Servers ignore notices they do not know** (docs/kernel.md,
  Messages for servers). diskd took every notice but `NOTE_IRQ` for
  `NOTE_ENDED` of the process it names, and would have dropped a
  signalled caller's read; fixed first. The pipe, console, network, IP,
  file servers, svcd, ntpd and init already ignored them. None answers
  `NOTE_INTR` yet: piped and consd are the next change, netd and ipd
  later (ipd's TCP read takes before it replies, a separate fix first).
- **Rejected: the kernel cuts the held call short** and tells the
  server it is gone. It loses or duplicates data on a part-way pipe or
  TCP write, and reports a sent frame as failed.

**Tests** (`tests/test_held_signals.py`, one hart and three) are listed
in the kernel commit; the decisive ones are no notice once the server
answered (red without the `ST_REPLY` check, on one hart, where the
handler has not yet run when the server looks) and none repeated after
the server ignored one (red without clearing the mark). The disk test
shows diskd's old loss only on three harts: on one, the readers run in
step and the signalled reader's read is always in flight, so its
interrupt comes first, the reply goes, and the kernel drops the stale
notice.
