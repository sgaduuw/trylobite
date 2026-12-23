# 2026-12-04 · An idle receive with a stopped caller skips the lap

Batch D of the signalling audit, item 15. While a stopped or held
caller's call waits (receive takes none, 2026-12-03), `PCB_CALLERS`
counts it, so every `receive` with nothing else to take walked the
calling slots, found nobody to take, and then walked the whole table,
243 slots, before it slept: on every rouse, such as each console
interrupt or each process's end, for as long as the job stayed stopped.

- **Measured first** (`tests/test_ipc.py`, `idle_receive_steps`): one
  hart, init roused by a notification and then receiving with nothing to
  take, (120 rouses less 40) / 80. 4,451 steps a rouse with no caller,
  6,856 with a stopped caller waiting: 2,405 more, 54%, nearly all the
  lap. Now 4,820, and 4,451 with no caller, as before.
- **Counted when needed, not kept.** Dax's option was a count of halted
  callers apart from the others, kept exact at stop, continue, kill,
  spawn held, release, the end of either process and the reuse of a
  slot. A count too high there would put a server to sleep with a call
  to take, a hang, for a speed gain in a rare state. Instead, when the
  walk of the calling slots finds nobody to take, `callers_in` counts the
  callers in those slots: each was passed over, so halted, and when they
  are every caller `PCB_CALLERS` counts, there is nothing to take
  anywhere and `receive` sleeps. Otherwise the lap runs as before. It is
  counted under the kernel lock at that moment. It trusts that
  `PCB_CALLERS` never counts fewer callers than wait, which holds
  because `call` is the only way into `ST_CALL` and every way out goes
  through `receive` or `Proc::ready`. Dax signed this off in review and
  withdrew the counter. The note pre-filter in `first_caller` and its
  invariant are untouched: the count asks nothing of the note.
- **Never inlined.** Inlined into `rk_sys_receive`, the count grew its
  frame and a rouse with no caller at all cost 342 steps more (4,793).
- **Where it degrades**: calling slots kept wide by callers that have
  gone cost a walk of them twice, still far short of the table.

**Tests**: `test_a_stopped_caller_costs_an_idle_receive_no_lap_of_the_table`
holds a rouse with a stopped caller under 5,800 steps (red before:
6,856). `test_receive_laps_for_a_caller_beside_a_stopped_one_its_bounds_leave_out`,
on a kernel whose calling slots are always wrong (`kernel_with_bounds`),
puts a stopped caller and a caller of another process in them and init's
other caller outside: the lap still finds it. A guard; it passes before
too. Hand mutants killed: skipping the lap when any caller is counted,
never lapping, always lapping, `<=` for `<`, counting callers of any
process, counting every record. The existing stopped-caller tests all
pass.

**Cost**: `make benchmark` 405,997,052 steps before and after; nothing
in it is stopped.
