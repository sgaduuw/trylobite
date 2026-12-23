# 2026-12-03 · piped and consd answer a held caller's signal

[A held call's server hears its caller's caught
signal](2026-12-03-a-held-calls-server-hears-its-callers-caught.md) gave
servers `NOTE_INTR`; none answered it, so a process that caught a signal
while reading an empty pipe or the console still waited for input before
its handler ran. The pipe and console servers now answer it, and the
kernel tells every held thread's server, not the first alone. The order
stays data first, then signals that tell the truth, then speed.

- **Every held thread's server is told** (owner's decision).
  `tell_server` marked the first held thread that lets the signal in;
  with two threads held in two servers, a first server that ignores the
  notice kept the handler waiting behind a call the second would have
  answered. `take_notice`'s pending check already drops the rest once a
  thread takes the signal. Two servers that answer before the handler
  runs may both answer `E_INTR`; each is true, as nothing of either call
  happened. Rejected: telling the servers one at a time, the next only
  when one ignores; a server cannot say it ignored a notice, and a
  timeout would be a guess.
- **piped answers as the call stands.** A held read has taken nothing,
  since a read is held only while its pipe has nothing for it: `E_INTR`,
  and the next read gets what is written later. A held write answers the
  count that went in, or `E_INTR` if none, so trystd's restart writes
  only the rest (#159's rule, nothing leaves the buffer before its
  reply, is untouched: an `E_INTR` answer moves nothing). The caller's
  entry is cleared, so no pass moves anything for it; piped keeps no
  other queue of held callers (`PP_PIPE` is answered at once).
- **consd answers `E_INTR` only through `NOTE_INTR`, but at a stop.** At
  Ctrl-C or Ctrl-Z consd answered every held read of the foreground
  `E_INTR` whenever the kill came back `KILL_CAUGHT`, which also means
  ignored or blocked: a reader ignoring `SIGINT` got `E_INTR` for a
  signal that did nothing. Now the kernel names a reader that catches
  it, and one that ignores or blocks it keeps its read. A read is
  answered once, with all it gets, so a held read has had nothing and
  `E_INTR` never loses part of a line. consd has no Ctrl-\ key.
- **A stop still ends the foreground's held reads** (`KILL_STOPPED`;
  superseded the same day by [A stop tells the held calls'
  servers](2026-12-03-a-stop-tells-the-held-calls-servers.md): the
  kernel tells the server). A stop tells no server, and a stopped reader
  that kept its read took what was typed after Ctrl-Z, meant for the
  shell: with that answer removed, the stop test's init got the `z`
  typed later and the stopped reader the `q` typed with the key. A
  process of a stopped group that itself ignores `SIGTSTP` still gets
  `E_INTR`, as before; trystd reads again. Rejected: leaving a stop's
  reads to `NOTE_INTR` too, which never comes for a stop, for that loss;
  and asking the kernel which readers stopped, a `SYS_PROC` per reader
  for a rare case.
- **A caught signal can lose the race to input, truthfully.** consd
  goes on reading after a caught Ctrl-C before its next `receive`, so
  input typed with the key, or the console closing, can answer the
  held read first; the read then reports what it got, the handler runs
  after, and the kernel drops the notice. Both are true answers.
- **Not yet answering**: the network server holds `NT_RECEIVE` until a
  frame comes, and the IP server holds UDP receives, TCP accepts and
  reads, and a TCP write while the peer's window is shut, all for as
  long as nothing arrives; those would gain from `NOTE_INTR` next (ipd's
  TCP read is fixed to take nothing on a failed reply, 2026-12-03). The
  disk server holds a read or write only while the disk works; the file
  server, svcd, ntpd and init answer each call at once.

**Tests**: `tests/test_held_signals.py` gains the two-server case (red on
the previous kernel on one hart and three); `tests/test_server_intr.py`
holds the pipe and console cases, the console ones typed in the debugger
so each key comes while the read is held. Hand mutants killed: piped's
read answering 0, write always `E_INTR` (the reader got 1,729 trytes)
or always the count; consd's notice answering 0 and the stop's answer
removed. Surviving, and equivalent: not clearing the entry in either
server (a pass that finds a caller no longer held fails its copy or
reply and takes nothing) and dropping the holds-nothing guard (the
kernel names only a held caller, and a reply to any other fails).
