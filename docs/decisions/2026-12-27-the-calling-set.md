# 2026-12-27 · receive finds its callers in its own record

Part of #234, the kernel lock split (B4b of
docs/superpowers/specs/2026-12-26-kernel-lock-split-design.md, Q-E).
`receive` found the next caller by reading each candidate's record: in
`ST_CALL`, with `PCB_PEER` this server. Once `K` is gone those words are
`P[c]`'s, a lock `receive` does not hold, and it would have to take one
per candidate to look. Now each server's record holds its calling set,
`PCB_CALLING`: a tryte a slot, 1 while that process waits in `ST_CALL`
for it. Everything `receive` reads to choose is the server's own, under
the `P[server]` it will hold in B4c. Only the chosen caller's record is
read after that, to take its call, which is where B4c's `try` goes.

- **Three functions, the only access.** `Proc::mark_calling` (from
  `call`, the only way into a call, and so from `pass`),
  `unmark_calling` (from `take` and `Proc::ready`, the only ways out) and
  `calling`, as the design's section 8.3 names them. They keep
  `PCB_CALLERS` and the bounds with the set, so no caller writes any of
  the four itself. In a checked build marking asserts the tryte was 0,
  unmarking that it was 1, and `Proc::enter` that a record leaving
  `ST_CALL` is no longer marked, so a new way out of a call that forgot
  to unmark fails at once.
- **The bounds stay.** The design had the set replace `PCB_CALL_LO` and
  `PCB_CALL_HI`. Walked whole, it would read 243 trytes to wrap round to
  a server's only caller one slot behind its last, some 500 steps a call
  (REASONED from the loop, not built). Kept as bounds on where the set is
  walked, they narrow it as they narrowed the table walk
  (2026-12-03-receive-walks-only-the-slots-that-may-be-calling.md), and
  their fallback, the whole set when they hold nobody to take while one
  calls, stays, so `test_receive_finds_callers_its_bounds_leave_out`
  still means what it says.
- **The halted test is unchanged.** `first_caller` still filters on the
  caller's `PCB_SIGNOTE`, then its process's halted words. Those reads
  of another record are racy by design (section 3.3) and need no lock.

## The set's place in the record

A word at offset `f` of a record spans trytes `f - 1` to `f + 1` (`claim`
clears from `addr() - 1`), so a tryte array must start at the first
tryte of a word. The first draft put the set at `PCB_PINNED + 3`, one
tryte in, and slot 242's tryte was the next record's first: the round
robin test took process 242 as a caller. It is now `PCB_PINNED + 2`,
with `include/layout.s` asserting that it starts a word and defining
`PCB_SIZE` from it, so its last tryte is the record's last. `take`
asserts the caller the set chose is calling, the other side of
`Proc::enter`'s check.

## Cost (MEASURED, laptop, detrytus eaed8c1, 1 hart, against main 31b4d95)

| | main | B4b |
|---|---|---|
| `receive_steps`, a call | 1,785 | 1,778 |
| the same, checked | 2,306 | 2,409 |
| `notice_steps`, a round | 2,981 | 2,972 |
| the same, checked | 3,628 | 3,729 |
| `make benchmark` | 81,432,736 | 81,401,275 |

A tryte read of the set costs no more than the state and peer reads it
replaces. With checks the set's asserts cost about 100 steps a round,
which moved `STEPS_PER_NOTICE` from 3,700 to 4,100: between 3,729 and
the 4,454 a receive costs that walks the notice flags again (5,211 with
checks). `STEPS_PER_CALL` stands at 3,000, between 2,409 and the 4,417
a call costs with `PCB_CALL_HI` never reset (6,248 with checks).

The set is 243 trytes a record, 3 pages of tables: a boot at the suite's
default RAM reports 95 pages against main's 92, with 45 free in both.

## Checks

Eight mutants, in both builds, over the IPC, signal, job-control,
kill and thread tests (535 tests, all passing at the base): `take` or
`Proc::ready` not unmarking, `unmark_calling` keeping the tryte,
`mark_calling` not setting it, no fallback lap, `callers_in` counting
none, halted callers taken, and no wrap. Each is killed in both builds,
by 4 to 207 tests, except `callers_in` counting none, which only costs
the lap and is killed by one, the idle-receive cost test.
