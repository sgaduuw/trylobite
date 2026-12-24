# 2026-12-12 · SIGFPE, the first synchronous signal (#266)

Since detrytus ISA 0.16 a division by zero traps with cause +10. The
firmware now hands that cause to the kernel (`EDELEG_ALL`); before, it
reached ring +1, which powers the machine off. A user process that
divides by zero faults with cause 10, as any fault; one that catches
`SIGFPE` (8, POSIX's number) can handle it.

- **Synchronous.** Every other signal is posted, pending, and taken on
  the way back to user mode by whichever thread lets it in. SIGFPE
  belongs to the thread that divided and to that instruction, so
  `rk_fault` delivers it there and then (`signal::fault`, through the
  same `deliver` as a posted signal), and it is never marked pending.
  Its frame goes on first; a pending signal the thread lets in is then
  taken in `resume` as ever, a frame on it, and runs its handler before
  SIGFPE's starts, as any two waiting signals do.
- **Default, ignored or blocked keep the fault path.** A process that
  does not catch SIGFPE, or whose dividing thread blocks it, ends
  exactly as a fault did before: `wait` says `WAIT_FAULTED` with cause
  10, and the console prints the fault line. So nothing that faults
  today changes, and ignoring or blocking a division by zero (undefined
  in POSIX) cannot loop forever on the same instruction. A frame with
  no room on the stack is a fault too, where a posted signal is a kill.
- **The frame's pc is the faulting `div`.** Returning from the handler
  runs it again and traps again, as POSIX has it; a handler that means
  to go on moves `SF_PC` past it (3 trytes: no compressed form
  divides), and finds the destination register unchanged. The test does
  both: the first return re-runs it, the second skips it.
- **Who reaches it.** rustc checks every divisor before it divides, so
  Rust only reaches the trap through trynum's `Word::wrapping_div` and
  `wrapping_rem`, the machine's instructions ([trynum's wrapping
  division by zero
  traps](2026-12-12-trynums-wrapping-division-by-zero-traps.md)). It
  matters for assembly and Trice. No `si_code` (`FPE_INTDIV`): the
  signal is the only cause, and the frame does not carry `tval`.
- **In the kernel** a division by zero is `kpanic`, as any trap there.
