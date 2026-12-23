# 2026-12-14 · pass: a server hands a held call to another (#297)

**Why.** For `/dev` (#297) fsd keeps the names, and each device has a
server of its own. An open of `/dev/null` reaches fsd, but the
descriptor must be the device server's, and `give`, `reserve` and `fill`
work only for the server holding the caller's call. The owner chose a
kernel primitive over a "redirect" reply that every runtime (trystd,
Trice's library, the asm shell) would retry at the named server: one
place, and no client changes.

**Decision.**
- `pass(pid, to, x, y)`, call 69. The held call goes to `to`'s queue as
  if `pid` had called it there, with the words `PASSED`, the passer's
  process, `x` and `y`, and the passer goes back to `receive`. It never
  waits on the device server.
- `PASSED` (−81) is below every `IO_` operation (asserted in ipc.rs).
  `call` refuses a negative first word, and a descriptor sends only
  `IO_` operations, so `PASSED` cannot be forged. The receiving server
  trusts a passed call by the passer's number: a device server accepts
  one only from `lookup("fs")`, so fsd's permission check cannot be
  skipped by calling the device server directly.
- Failure keeps the call with the passer (no process `to`; `to` the
  passer or the caller itself), so fsd can still answer an error.
  Success frees what the passer reserved and did not fill, as `reply`
  does.
- The caller's `a4` and `a5` come back as `x` and `y`, as `iocall`'s
  are rewritten; keeping the originals would cost kernel state for
  registers no runtime relies on.
- A caught signal already waiting when the call is passed cuts it short
  with `E_INTR` at once (`signal::interrupt_sleeper`). Requeued, it is
  a call that `to` has done nothing of, and left alone nothing would
  ever tell `to` of the signal, since the server was told by a mark
  made for the passer.

**Test.** `tests/test_pass.py`: a front server passing to a back one.
The back sees `PASSED` and the front's number, its reply and
descriptor reach the caller, and `PASSED` from a plain call is refused.
Passing to itself, to nobody or to the caller fails with the front
still holding the call; a reservation the front left is free again (red
without the release: the back's descriptor went to 1, not 0); and a
back server that ends holding the call fails it. A caller with a caught
signal waiting when its call is passed gets `E_INTR` (red without the
cut-short: the back answered it).
