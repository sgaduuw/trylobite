# 2026-12-04 · A signal a busy thread gives up is told then

Batch D of the signalling audit, item 8. `post` leaves a caught signal
to a thread that lets it in and is running or ready, since that thread
takes it on its way back to user mode, and then wakes no sleeper and
tells no server. If that thread blocked the signal first (`sigmask`, or
`sigreturn` putting back a mask) or ended (`thread_exit`), nobody was
ever told: a sibling held in a server kept its call, one in a wait a
signal cuts short kept waiting, and the handler waited for that call to
end by itself, which for a console, pipe, netd or ipd read may be never.
It needs more than one hart: on one, the thread is never in user mode
while another sends.

- **Sherlock's fix: act on it again** (`given_up`). `post`'s body after
  the stop and continue rules is `act_on`, and each of the three routes
  calls `given_up` with the signals it gives up: `sigmask` and
  `sigreturn` the ones blocked now that were not before, `thread_exit`
  every one the thread let in, after blocking all of them in its record
  so that it no longer counts as busy. Each such signal still waiting is
  acted on as `post` would: a sleeper woken with `E_INTR`, or each held
  thread's server told, and nothing if another thread that lets it in is
  running or ready, which will do the same when it gives it up.
- **Once a signal.** A signal the thread lets in and that waits when it
  enters the kernel was sent while it ran in user mode, since it takes
  every such signal each time it goes back there; so every `post` of it
  found the thread busy and told nobody. `given_up` is the first to wake
  or tell for it. Blocking a signal already blocked gives nothing up
  (`new & !old`), so a server that ignored the notice hears no more of it.
- **Stopped processes** go through `act_on` as through `post`: a stop
  marked each held thread already, and a caught signal to a stopped
  process is told of, as before. `NOTE_INTR` stays first among notices;
  nothing in its order changes.
- **The ending test** in `given_up` is `post`'s: once one signal ends the
  process, the rest are not acted on. Reaching it needs a waiting signal
  whose action `sigaction` changed from caught to the default meanwhile;
  no test drives it.

**Tests** (`tests/test_busy_signals.py`, three harts): a client thread
in user mode on another hart blocks the signal by `sigmask`, by
`sigreturn`, or ends, just after the kill, while a sibling is held by
init: init must get `NOTE_INTR` naming the sibling, which then runs the
handler. All three red on the previous kernel (init's alarm, not the
notice). The order rests on the clock, not a message: `post` walks the
table for a process with threads and took about 18,000 ticks there,
more than a time slice, so a message sent after it reaches the thread
only after a timer trap has let it take the signal itself. The thread
spins until 7,000 ticks after it is back in user mode, and init checks,
by reading that moment back through the held sibling, that its kill
began at least 1,000 ticks before (else the run says `LATE`). A fourth
case puts a third thread asleep in `recv`: it is woken with `E_INTR` and
runs the handler, and no server is told (red: it slept on, and the run
ended in a deadlock). A fifth, on one hart and three, pins once a
signal: a thread blocking a signal it already blocks does not tell the
server again after it ignored the notice. Hand mutants killed: no call
in `sigmask`, in `sigreturn` or in `thread_exit`; the ending thread not
blocking its signals; `sigmask` giving up every blocked signal, or old
and new; `given_up` acting on signals not waiting. Surviving: dropping
the ending test (above).

**Cost**: `make benchmark` 405,996,865 steps before, 405,997,052 after.
