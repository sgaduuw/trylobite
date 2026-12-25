# 2026-12-25 · ipd walks only the held calls (#234)

After [ipd stopped polling every connection](2026-12-25-ipd-stops-polling-every-connection.md),
the largest scans left before each receive were `held::serve` and
`Calls::earliest`. Both already stopped at the last held call, but the table
is by the caller's number, so a few calls held by high-numbered threads cost
a walk to the highest of them: about 28 slots for each receive, and 13 to
16% of ipd's steps.

**The numbers of those holding a call are kept, lowest first.** `Calls.pids`
holds them, its first `held` in use. `hold` puts a new one in its place,
moving those above it up; `forget` takes one out, moving them down. That is
work in proportion to the calls held, on a hold or an answer, which are much
rarer than receives. `serve`, `expire` and `earliest` walk `pids[..held]`.

**Lowest first, so nothing is served in a new order.** A list kept in the
order calls arrive would be cheaper to change, but two threads reading one
connection would then be served in another order than the table's.

**A walk that answers what it serves.** Serving or expiring a call can
answer it, which takes its number out and moves the next one down into its
place; a write that put some in holds its call again, in the same place.
Nothing else changes the list during a walk. `Calls::after` says where the
walk goes next, so `serve` and `expire` need no copy of the list. A test
walks a list while answering some of it, and checks each number is seen once.
That test drives its own copy of the loop: `serve` and `expire` are in
held.tst, which needs the kernel, so no unit test reaches them, and a review
found that `i += 1` in place of `after` in `serve` passes every test. A call
after an answered one would then wait for the next receive, or the next
alarm. Closing that needs a test that has two held calls become ready in one
`serve`, which none of the TCP tests sets up yet.

**Measured**, on coruscant with detrytus e096a4c (steps per request, a long
run less a short one, against main after #408):

| | before | after |
|---|---:|---:|
| ipd, small request | 42,722 | 37,478 (−12%) |
| ipd, big4 request | 785,877 | 672,407 (−14%) |
| whole system, small | 204,220 | 194,992 (−4.5%) |
| whole system, big4 | 2,690,975 | 2,570,248 (−4.5%) |

Neither walk is among ipd's largest regions now. What is left at the top is
the work of the frames themselves (`Frame::put`, `ip::head`) and `tcp::step`.
