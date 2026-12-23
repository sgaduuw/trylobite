# 2026-12-03 · The pipe server walks only its held calls

`pp_serve` walked all 243 `pp_kinds` entries after every held read or
write and every end closing, again while anything moved, at 9
instructions a slot. On `make benchmark` that was about 21% of all
steps, almost all of it on empty slots: 1.4 held calls a pass (the
slot-scan investigation). Two commits, the order unchanged.

- **A pointer stride.** The walk steps a pointer through `pp_kinds`
  with the end in a register: a load, a branch, an add and a compare a
  slot. The process number and offset are worked out only for a held
  call.
- **Bounds on the held slots.** `pp_lo` and `pp_hi` are the `pp_kinds`
  entries of the lowest and highest slot that may hold a call, and the
  walk covers only them, upward as before, so the order is the same:
  process order, again while anything moves. The one place a call is
  held (`pp_read` and `pp_write`, shared code) widens them. Each pass
  sets them to the calls it leaves held: nothing is held during a pass,
  since the server is one thread and holds only on a call it receives,
  and the pass visits every held call. Bounds too wide only cost steps,
  so nothing else narrows them: `NOTE_ENDED` clears a call and leaves
  the bounds, and a count, which would drop for a process that held
  nothing, was rejected for that reason. Empty is `pp_lo` past the last
  entry and `pp_hi` before the first.
- **Rejected: a list of held calls** in slot order, or serving only the
  pipe an event touched. Each saves no more here, where a pipeline's
  processes sit in neighbouring slots, and a list that disagrees with
  `pp_kinds` is a call never answered, where a bound that is too wide
  is only slower.
- **Pinned**: held calls on two pipes from slots 2, 3, 241 and 242 come
  in process order (the 2026-12-03 pins at both ends of the table);
  processes that held nothing ending around a held reader; calls held
  below and above what the last pass left held. They passed before
  either commit; the order tests fail with the walk run from the top
  down, and the bounds tests with each upkeep step taken out (no widen
  of either bound, no recompute of either, a hold that replaces rather
  than widens, a walk that stops short of `pp_hi`).

**Measured**, 2026-12-03, one hart. piped's own steps per pipe request
(5 trytes written or read from slot 0 on its own pipe, 50 against 150
pairs, trace steps at piped's code addresses) and every step of the
machine per request, and `make benchmark`:

| | piped per request | machine per request | benchmark |
|---|---|---|---|
| before (c8d8a6a) | 4,508.5 | 10,150.7 | 581,912,383 |
| pointer stride | 2,083.0 | 7,725.2 | 517,043,615 |
| and bounds | 161.0 | 5,803.2 | 466,117,892 |

The benchmark's 115.8 million steps (19.9%) fall short of the
investigation's estimate of 127.7 million; its measurements carried
about 2 points of scheduling noise. A client in a high slot with
another held low costs the slots between them (at most the 243 every
pass cost before this change).
piped's image: 6,449 trytes past `V_USER` before, 6,500 after, of 9,842.
