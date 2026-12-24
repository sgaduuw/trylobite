# 2026-12-04 · Docs and harness fixes from the signalling audit

Batch F of the audit: no behaviour of the kernel or the servers changed.

- **Descriptor and handle counts** in `docs/kernel.md` (audit item 16) were
  already corrected by the earlier docs work: they say 0 to 80 and 0 to 242
  (`NDESC` 81, `NHANDLE` 243). The "0 to 8" left are block windows, nine.
- **Job control** said a stopped thread is never cut short with `E_INTR`.
  It is: a caught signal cuts short a stopped process's queued call or wait
  (`signal::interruptible`; `test_a_caught_signal_to_a_stopped_queued_caller_cuts_the_call_short`),
  and a call a server holds is told of it. Only a thread already parked as
  `ST_STOPPED` takes nothing until `SIGCONT`.
- **A TCP read after `FIN` then `RST` gives 0**, not `E_RESET`: `ipd`
  answers the `FIN` before it looks at the reset, and nothing on the read
  side is lost. Documented, not changed.
- **`CALL_`** (`tests/kernel.py`) passed a failed lookup on as a pid. It now
  looks again on `E_INTR` and exits with `LOOKUP_FAILED` (7777) on any
  other negative result. `tests/test_call_macro.py` expands one lookup of
  an empty name and checks that it stops (it fails with the check removed).
- **`E_INTR` is fatal, by design,** in `fsd`'s `disk_call` and in `ipd`'s
  startup: neither catches a signal and `diskd` and `netd` never answer
  `NOTE_INTR`. A comment at each says it must change if that does.
