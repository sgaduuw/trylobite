# 2026-12-05 · Process numbers in one multiply, and diskd counts its waiting calls (#189)

After ISA 0.15 the top of the httpd profile was the disk server's
`dk_next` (0.28 steps a byte) and the kernel's process-record arithmetic:
`Proc::of` 0.24, `kdata::procs_base` 0.12 and `Proc::pid` about 0.14.

- **`Proc::of` is one `mul`.** detrytus' translator emits a single
  `mul` for a product only when LLVM marks it `nuw`, the type has 20 bits
  or fewer, or a constant below 2^(41 - bits) (512 for an i32); any other
  32-bit product is split into 16-bit halves, about 25 instructions with
  the wrap. `pid as i32 * PCB_SIZE` (2541) was such a product. It is now
  `(pid as u32).unchecked_mul(PCB_SIZE)` added with `ptr::add`, so `mul
  nuw` and `getelementptr inbounds nuw` (whose offset the translator adds as it
  is, with no sign fix): 11 instructions, from about 38 with the call to
  `procs_base`. Sound because a pid is in 0..NPROC, so the product is
  below 2^20 and the record is in the table. `procs_base` and `of` are
  `#[inline(always)]`, which also lets LLVM drop the sign-extend and
  truncate between `space()`'s 32-bit load and `of`.
- **`Proc::pid` is one `div`.** `byte_offset_from_unsigned` and a
  `usize` division: LLVM's `udiv` is the translator's bare `div`, where
  `sdiv` wraps and sign-extends on both sides and the i64 result needed
  its high limb made. 12 instructions, from about 44.
- **`user_at` takes its page and offset with a `div` and a `rem`.**
  Unsigned, as above. The remainder is of `from + PAGE` rather than of
  `from`: LLVM pairs a `urem` with the `udiv` of the same operands and
  rewrites it as `from - k * PAGE`, a product without `nuw`, so split
  again (16 instructions; the old `from - pages(k)` met the same fate,
  InstCombine turning it into `k * -PAGE + from`). The add is one.
  This leans on what LLVM does, not on a contract; should it learn to
  see through the add, the cost comes back, not a wrong answer.
- **diskd counts the calls waiting in `dk_ops` (`dk_queued`)** and
  goes straight back to receive when none waits, rather than look
  through all NPROC entries after every operation. A call that finds the
  disk idle with no other waiting starts at once: fsd, the usual client,
  calls one block at a time, and the look from `dk_last`, its own slot,
  went all the way round to find it. With several waiting the round
  robin from `dk_last` is as it was. The count moves only with an
  entry: up where a call is put in an empty one, down in `dk_start` and
  for NOTE_ENDED only when the entry held a call (the command in flight
  is not in `dk_ops`). A count too high costs a look; one too low would
  strand a call, which the tests catch.

Other `as i32 * CONST` products in the kernel (`Desc::of` by 9, `words`
by 3, `names` by 15) are below 512 and already one `mul`; those still
split (spawn, `sample_load`, `sigreturn`, `set_ids`) are not on a
message's path.

Measured as for ISA 0.15 (one download of 1,476,822 bytes over `--net
user --forward --live`, the profiling detrytus e94591b without the JIT,
matched builds): 5,800,206 steps, 3.9 a byte, on main 6d1c5f0; 4,858,931
(3.3) with the kernel's arithmetic and the count; 4,654,276 (3.2) with
a lone call started at once. The kernel's share fell by about 739,000
(0.50 a byte) and diskd's from 413,668 steps to 8,360. What is left at
the top: fsd's `fs_find` (0.27), resume (0.23), ktrap (0.17) and
`user_at` (0.18 over its blocks).

**Tests.** The suite passes as it was, but for
`test_an_event_wakes_hart_0_when_it_has_nothing_to_do`, whose plug at
400,000 had a window from about 60,000 to 400,000 at main and to 385,000
with the faster kernel: it plugs at 200,000 now. New in
`tests/test_disk.py`: four processes writing at once are all served (it
fails if two calls never wait together, checked by making diskd quit at
a count of 2), and a lone client's call costs under 6,300 steps
(measured 10,313 at main, 7,648 with the count alone, 4,980 now). A
NOTE_ENDED that counts down without checking its entry fails both the
new test and the killed-in-flight one. `Proc::of` and `Proc::pid`
agreeing over the whole table is what
`test_a_reused_slot_does_not_see_its_old_tenants_translations` walks
(slots 2 to NPROC - 1); a wrong divisor in `pid` fails it.
