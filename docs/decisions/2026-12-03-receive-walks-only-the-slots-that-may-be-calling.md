# 2026-12-03 · receive walks only the slots that may be calling

`receive` found its next caller by walking the process table from the
slot after `PCB_TURN`, wrapping, to the first process in `ST_CALL` to
it: 8 steps a slot, and a whole lap for a server with one client, which
finds that client again 242 slots on. On `make benchmark` that was
46.2M steps, 7.7% (an investigation of the all-slot scans, 2026-12-03,
at b61320d). The order those walks give is now the rule
(docs/kernel.md, Messages for servers): callers waiting together are
taken round robin by slot, from the one after the last taken.

- **Calling slots.** Each server keeps `PCB_CALL_LO` and `PCB_CALL_HI`
  (trytes 162 and 165, free since `PCB_NOTES` outgrew them). `call`,
  the only place a process starts to call, sets both to the caller's
  slot when `PCB_CALLERS` is 0, else widens them to take it in. So
  while `PCB_CALLERS` counts any, every caller is in them; a caller
  that leaves (taken, killed, cut short by a signal, its server gone)
  leaves them as wide as they were, which costs a visit, nothing more.
- **The same lap, over fewer slots.** `next_caller(after, start, end)`
  walks from the slot after `PCB_TURN` (or `start`, if later) up to
  `end`, then from `start` up to `PCB_TURN`: the slots from `start` to
  `end` in the order a lap of the whole table takes them. No slot
  outside the calling slots calls, so the first caller found in them is
  the one the whole lap would find, and the order cannot change.
- **The whole table if they find nobody.** If the calling slots hold
  no caller while `PCB_CALLERS` says one waits, they were kept wrong,
  and `receive` walks the whole table (`next_caller` over all of it),
  as before: a mistake in them costs time, never a call. For the same
  promise `receive` clamps them to the table's slot numbers before they
  become addresses: `call` stores only slot numbers, but a wrong value
  must never walk past the table, or between two records' starts.
- **Set at call, not reset at receive.** The plan had `receive` reset
  them when `PCB_CALLERS` is 0, and `call` widen from there. Setting
  them in `call`, in the statement that counts the caller, keeps the
  rule in one place, needs no value for "none" (a reset to something
  `call` widens from), and a new slot's zeroed record needs nothing.
  Both keep the same rule; this one has one writer.
- **Where it degrades.** A server whose callers never all leave keeps
  widening: with one client at a low slot and others marching up the
  table, it walks toward the whole lap again, today's cost at worst. A
  set of calling slots per server, checked on each find, is the next
  step if a workload shows that.

**Tests** (`tests/test_ipc.py`), all passing before the change and
after, at one hart and three: several waiting callers come in the
order after the last taken; callers at 240 to 242 and 1 and 2 wrap; a
waiting caller killed is never received; a call cut short by a caught
signal gets `E_INTR` and its second call comes once; a server that
ends fails each call, held or waiting, once; a child abandoned while
loading, whose zeroed record names process 0 as its peer, is never a
caller of process 0. Walking from the table's first slot instead of
after `PCB_TURN` fails the first two, and so does starting the bounded
walk at `PCB_CALL_LO`. The fallback has its own: the first test on a
copy of the kernel whose system-call entry sets the caller's own
calling slots (`kernel_with_bounds`, with `build`'s new `kernel=`).
Set empty, so that every `receive` finds nobody in them, it serves
each caller once, in the same order, and without the fallback the
machine stops with "deadlock, every process is waiting". Set outside
the table (-5 and 1,000), it does the same, and without the clamp
receive serves 3, 4 and 5 and loses the calls of 1 and 2. Every test above
still passes when `call` never resets the bounds (they only widen), so
one more holds the narrowing to a step budget:
`test_receive_walks_only_the_slots_calling_now`, at one hart, where the
step count does not move between runs, has init call a server after
a caller in slot 240 has come and gone. Per call (60 calls less 20):
2,753 steps, 4,675 with no reset, 4,493 with the whole table's walk;
the bound is 3,600.

**Measured**, 2026-12-03, one hart, detrytus `--stats` for the steps
and a `--trace` of the same runs for the steps whose pc lies in
`rk_sys_receive` or `next_caller` (every server's receives, sleeping
ones too), per request as (n = 120 less n = 40) / 80 requests; the
programs make that many `FS_GETCWD` calls to the file server, or that
many one-tryte write and read pairs on a pipe:

| per request | before (d991a2f) | after |
|---|---|---|
| file-server call, all steps | 25,378 | 20,079 |
| file-server call, in receive | 6,424 | 735 |
| pipe request, all steps | 10,072 | 8,307 |
| pipe request, in receive | 2,140 | 245 |

`make benchmark`: 584,097,024 steps before, 565,952,261 after (-3.1%),
the same `wc` line. The investigation expected about 7.4% from
receive's walks alone. Counted on the benchmark under the debugger (a
kernel that counts, in each server's record, the slots its walks visit:
not committed), the bounds do what they should: piped took 32,147
callers in 32,879 visits, 1.02 a call against 150.6 before; diskd
2,217 in 2,217, the file server 1,074 in 1,081; no whole-table walk at
all. So the walks save about the 45M expected; the rest of the
gap is piped itself. With `ps` after the benchmark's pipeline (the
review, 2026-12-03), piped's user-mode time went from 137,555,531
ticks before to 158,879,545 after, about 21.3M more, while the file
server's and diskd's stayed within a few hundred ticks: once receive
is faster, piped does more of its own work each time it wakes, and
its slot loop (its passes over all 243 slots) is the next target, on
a branch of its own. The fixed workloads above, where scheduling
cannot move, show the saving in receive whole.
