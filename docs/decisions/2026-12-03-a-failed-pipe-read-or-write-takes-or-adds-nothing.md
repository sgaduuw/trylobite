# 2026-12-03 · A failed pipe read or write takes or adds nothing

The pipe server took a read's trytes out of the ring (`pp_take`, which
moved the head and count) before `SYS_COPYOUT`, so a read whose copy
failed answered `E_FAULT` with the trytes gone for every reader. Found
while measuring piped's slot scans: write 5, close the write end, read
into an address nobody has, then read 9, and the last read gave 0, not
5. The owner's order is data safety, then correct signals, then speed,
and a call that reports an error did not happen.

- **A read copies straight from the ring, then takes.** One copy out,
  or two when what the pipe holds runs past its buffer's end; the head
  and count move only once both have succeeded, so a failure in the
  second leaves everything in place (the caller's buffer may hold the
  first part, as a failed Unix read may leave its buffer). Staging
  through `pp_tmp`, copying the trytes there without taking them, was
  the smaller change but kept a loop of 11 instructions a tryte
  (counted from the source) on every read; copying from the ring drops
  it. `pp_take` is gone; writes keep
  `pp_put` and `pp_tmp`.
- **A held reader killed before it is answered** took the same path,
  with the copy failing `E_NOPROC`: a kill readies the reader at once,
  but the server hears `NOTE_ENDED` only once it has gone, and the run
  queue is first come, first served. The test closes a second pipe's
  read end before the kill, so `NOTE_CLOSED` queues the server ahead of
  the dying child; red on one hart, where that order holds. Elsewhere
  it passes without reaching the failing copy.
- **The answer is the commit point.** A reader killed after its copy
  succeeded but before the reply (another hart, or a timer preemption,
  in the dozen instructions between) made the reply fail `E_NOPROC`
  with the ring already moved. Now the server answers once the copies
  succeed and moves the head and count only if the reply returned 0;
  the server is one thread, so nothing touches the ring between the
  copy and the reply, and a kill after a successful reply is a kill
  after the read. No test lands a kill in that window deterministically.
  Checked once by hand instead: a throwaway piped that killed a reader
  (not init) itself just before answering lost the 5 trytes with the
  old order (init then read 0) and kept them with this one (init read
  5).
- **The write side had no half-written chunk**: each chunk is copied in
  to `pp_tmp` before the ring changes. It had the same fault across
  chunks: a write whose later chunk failed answered `E_FAULT` with the
  earlier ones in the pipe, where a reader may have them. It now answers
  how much went in, as a Unix write does, and `E_FAULT` only when none
  did; the 2026-11-22 rule that a writer never sees a short count holds
  for every write whose buffer is the caller's. Checking the whole
  buffer before the first chunk was rejected: a thread of the writer
  can change its memory while the call is held, so the check proves
  nothing by the last chunk.
- **Pinned, not promised**: two readers of one pipe, the lower process
  gets data first; two writers past the room, the lower process goes
  ahead even when the higher was held first, its whole write landing
  between the other's first 729 trytes and the rest. Both follow from
  `pp_serve` walking the slots in order. The tests gate the later
  process on init's word and poll `SYS_PROC` until each is held, so
  arrival is the same on one hart and three, and both fail when the
  walk runs from the top down.
- **A write with chunks in when its last reader goes answers the
  count** (the owner decided, 2026-12-03, as Linux does). It answered
  `E_PIPE` though part of it had gone in, and the reader may have had
  some of that before it closed. Now it answers how much went in and is
  still sent `SIGPIPE`, so a writer that does not catch or ignore it
  ends as before; one that does sees the count, and its next write is
  `E_PIPE`. A write with none of it in is `E_PIPE`, as before. trystd's
  `write_all` writes again after a short count, so a Rust writer still
  ends with `BrokenPipe`. The owner kept the other two answers as they
  are: a write whose buffer fails part way answers the count, and a
  read round the ring whose second copy fails is `E_FAULT` and takes
  nothing.
