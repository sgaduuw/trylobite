# 2026-12-02 · io::copy writes a third of a block at a time

Since file data is copied on write, every write call into a committed
block copies that block and sums it whole, and `io::copy` wrote 256
trytes a call: some 77 copies and sums for each 19,683-tryte block `cp`
wrote.

- **`COPY_CHUNK` is 6,561 (3⁸), for `copy` alone.** A file write stops
  at the end of its block, so a divisor of the block keeps each call in
  one block: three calls a block. `CHUNK` stays 256 for
  `read_to_end`, `BufReader` and standard input and output, whose
  buffers are static (in every program's image) or need no more; a
  read call does not copy a block as a write does.
- **Not a whole block.** One call a block would also skip the read and
  check of the old data, but the buffer is on the caller's stack. A
  main stack grows as it is reached; a thread's is a fixed heap block,
  `thread::DEFAULT_STACK` 16,384 trytes, which a 19,683-tryte buffer
  would overrun with nothing to catch it. A heap buffer would cost the
  small tools a page they now do without. 6,561 leaves a default
  thread some 9,800 trytes. Only `cp` (and `fs::copy`, which `cp` does
  not use) calls `copy` today.
- **Measured** (`detrytus --stats`, one hart, step limit lifted,
  2026-12-02): `cp`'s test 28,016,930 steps at 8803633 and 10,403,075
  now, under the 24,025,103 of before copy on write; its budget is
  11.5M, down from 31M. The redirected-files (19,652,197), daemons
  (9,526,581) and two-writers (16,569,465) tests do not call `copy` and
  did not move. `tests/rstd.rs` counts the write calls of a one-block
  copy: 3, and 77 with the old chunk.
