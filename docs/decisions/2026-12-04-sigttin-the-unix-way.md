# 2026-12-04 · SIGTTIN the Unix way

Batch E of the signalling audit, item 9. Dax ruled, Eelco approved.
consd's `cn_ttin` sent a background reader's group `SIGTTIN` and
answered `E_INTR` if `killpg` said `KILL_STOPPED`, else `E_IO`. Both
halves were wrong. `KILL_STOPPED` means any member stopped, or was
stopped already, so a job whose leader was stopped and whose reader
ignored `SIGTTIN` got `E_INTR`, and trystd called again for ever (a
livelock). And a reader that caught `SIGTTIN` got `E_IO`, where Unix
runs its handler and gives `EINTR`, so it may read again. This
supersedes "caught means `E_IO`", which the old code did and the
2026-12-03 entry described as `E_INTR` or `E_IO`.

- **Unix's answer.** A reader whose process ignores `SIGTTIN`, or whose
  reading thread blocks it, gets `E_IO`, and nothing is sent: it would
  stop nothing, or wait pending until unblocked and stop the reader
  then. Otherwise consd sends `killpg(group, KILL_ANY, SIGTTIN)` and
  answers `E_INTR`, whatever `killpg` returned: by default the group
  stops and reads again once it goes on, and a reader that catches it
  reads again after its handler. consd answers `E_INTR` itself rather
  than wait for `NOTE_INTR`, which may never name the reader if another
  thread takes the signal.
- **Decided before sending, by a probe.** `proc` reports three more
  words: `PI_SIGMASK` (21, the slot's own thread mask), `PI_SIGIGN` (24)
  and `PI_SIGCATCH` (27, both its process's), and `PROCINFO` goes from
  21 to 30. The name ends at tryte 19, so the three words are free and
  aligned. consd tests SIGTTIN's bit with `div` and `rem`, as the
  machine has no binary operations. A reader gone before `proc` answers
  has its entry cleared and gets `E_IO`. The probe and the send are not
  atomic: another thread of the reader's process may change the action
  in between, and the read then gets the answer the old action earned.
  That is harmless, Dax ruled: nothing is lost, since a held read has
  had no input, and either answer means call again or give up.
- **Why not split `KILL_CAUGHT`.** A `KILL_IGNORED` result arrives only
  after the signal is sent, too late for a blocked one, which is left
  pending and would stop the reader at its unblock; a group's result
  mixes members and threads (one blocks, another does not); `SIGCONT`
  is a special case of it; and about 60 test asserts would change. If a
  second user wants the split, `KILL_IGNORED` = 4 is free.
- **Gap: orphaned process groups.** Unix answers `EIO` without a signal
  to a background reader whose group is orphaned (no member has a
  parent outside the group in the same session), since nobody would
  set it going. trylobite has no sessions, and consd still sends
  `SIGTTIN` there. Recorded, not fixed. (Fixed 2026-12-13, #180: see
  "Orphaned groups read E_IO".)
- **Every user sizes its buffer by name.** `bin/top.rs` and trystd's
  `os.rs` use `PROCINFO + 4` and the tests `.words PROCINFO / 3`, but
  for one, `tests/test_ipc.py`'s `SERVER_DATA`, which said `.words 7`
  and now names the constant.

**Tests** (each on 1 and 3 harts, seen red first on the old consd):
`tests/test_job_control.py`: a job member ignoring `SIGTTIN`, its
leader stopped, gets `E_IO` and the third member is not stopped (was
`E_INTR`, and the third stopped); a reader blocking it gets `E_IO` and
is not stopped at its unblock (was stopped); a reader catching it gets
`E_INTR` after one handler run, and its next read, in the foreground,
the key (was `E_IO`); a thread blocking it while its first thread does
not gets `E_IO` and nothing is sent (was: the process stopped); the
default stop, as before. `tests/test_sysinfo.py`: proc's three sets for
a process and its thread (all 0 with the names but no kernel fill).
Hand mutants, each failing at least one: in the kernel, IGN and CATCH
swapped, and the process's mask for the slot's; in consd, `killpg`'s
result used again, no ignore check, no mask check, the group leader's
slot probed for the reader's, sending before deciding, `E_IO` for a
caught signal, and skipping `killpg` for one. `killpg`'s result shows
only in the caught test: where consd decides `E_IO` it sends nothing,
so there is no result to misuse.

**Measured**: consd's image 3,961 trytes before, 4,030 after (+69: the
30-tryte buffer and the probe), of the 9,842 its assert allows. The
kernel's code 59,057 trytes on main before, 59,207 after (+150, 58,647
spare). `make benchmark` took 405,759,633 steps on both, measured on the
same machine: consd is not on its path. (The figure differs from the
405,997,052 recorded on another run ([A signal a busy thread gives up is
told then](2026-12-04-a-signal-a-busy-thread-gives-up-is-told-then.md));
the +187 since batch C matches.)
