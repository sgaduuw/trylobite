# 2026-12-03 · A stop tells the held calls' servers

[piped and consd answer a held caller's
signal](2026-12-03-piped-and-consd-answer-a-held-callers-signal.md) kept
consd answering its foreground's held reads `E_INTR` at Ctrl-Z, because
a stop told no server and a stopped reader that kept its read took what
was typed after the key. The owner chose the kernel's notice instead
(review, concern 1): consd's only source of `E_INTR` for its foreground
is now `NOTE_INTR`.

- **A stop marks each held thread** (`stop()`, `mark_held`, shared with
  `tell_server`), and `take_notice` names a marked caller still held
  whose process is stopped, or which has a caught signal waiting
  (`signal::should_answer`). A `SIGCONT` before the server looks makes
  the mark name nobody. Servers answer as for a signal: piped's stopped
  reader gets `E_INTR` and what is written meanwhile waits for its next
  read; a stopped writer gets its count. True of each call, and trystd
  calls again after `SIGCONT`. Servers that ignore the notice (diskd,
  netd, ipd, fsd) hold the call as before.
- **`NOTE_INTR` comes first among the notices.** The notice alone was
  not enough: consd's next `receive` gave the console's `NOTE_IRQ` first,
  and the interrupt's drain handed the stopped reader the input typed
  with Ctrl-Z (init got the later z, 6 of 6 runs). `NOTE_INTR` is the
  one notice about a call the server holds now, checked as it is given,
  so putting it first costs the others one `receive` at most; it was
  last only because it came last. The proposal was to reuse `NOTE_INTR`
  as it stood; this order is the change it needed.
- **A key ends consd's pass.** Even with the order, the drain went on
  reading in the same pass and gave the input before consd received.
  After a key that signalled, consd arms the console and receives, so
  the notices come before the rest of what was typed. A key typed ahead
  and found at `CN_FOREGROUND` keeps going on: `cn_give` answers every
  held reader while the buffer holds anything, so none can be the
  foreground's.
- **No reader outside the foreground gets input.** `cn_give` asks
  `cn_ttin` before giving to any reader, and with a foreground set a
  reader of another group (init's aside) gets `SIGTTIN` and `E_INTR` or
  `E_IO`, never input; `getpgrp` maps a thread's slot to its process. A
  member of a stopped job that ignores `SIGTSTP` keeps its read while
  its group still has the console, as on a Unix terminal, and is sent
  `SIGTTIN` once the shell takes the console back. With no foreground
  (`NO_FOREGROUND`, as vi names), anyone may read, as before.
- **The thread bug goes with the stop loop.** `cn_kill` compared each
  reader's slot with `cn_fg`, a process number, so a non-main thread's
  read of a stopped foreground was missed. consd now compares no reader
  with the foreground; the kernel names the thread.
- **Each mark names a call at most once**, so one signal gives each held
  thread's server at most one notice (decision B, docs/kernel.md
  Signals). `E_INTR` always means call again, whoever answers it: a
  handler's interruption, a stopped process's held call, or `SIGTTIN`
  (docs/kernel.md Signals, `include/layout.s` getc rows).

**Tests**: `tests/test_held_signals.py`: a stop reaches the server, a
`SIGCONT` before it looks drops the notice, `NOTE_INTR` comes before a
notification. `tests/test_server_intr.py`: the Ctrl-Z input test without
consd's stop loop, a non-main thread's read of a stopped foreground, a
job member ignoring `SIGTSTP`, Ctrl-Z to a reader catching `SIGTSTP`,
and a stopped pipe reader. Each was red first, by the change it pins or
a mutant of it (listed in the commits).
