# 2026-12-25 · ipd stops polling every connection (#234)

ipd is a single thread. Before every `sys::receive` it serves what it holds
and rearms its alarm. Profiled by its own labels, about half of what it ran
went to scans that found nothing: a closure over the held calls looking for
an accept for each connection, `tcp::step` over all 32 connections, and
`Tcp::earliest` over all of them again. A small HTTP request costs ipd 7
receives and a big one about 300, so those scans ran on every one of them.

**An accept is answered where the connection is stepped.** `held::serve`
searched the 243-slot table for each connection that had become established.
Now `tcp::step` checks whether the connection's parent holds an accept
(`Calls::accepts`, one slot) and answers it there. `held::serve` passes over
accepts.

**The connection walks stop at `top`.** `Tcp.top` is one past the highest
connection that is not `Free`. Only `alloc` makes a connection live, and it
raises `top`. After stepping, `lower` drops it past freed connections at the
end. `serve`, `timers` and `Tcp::earliest` walk `0..top`.

**rearm skips an unchanged alarm.** `Server.armed` is the deadline the kernel
holds for ipd, or None. A NOTE_ALARM clears it, since the kernel cleared the
alarm when it rang. When the earliest deadline equals `armed`, rearm makes no
call. Between a ring and its notice rearm may skip the call or set a new
alarm, and it never leaves a deadline without one.

**Measured**, on coruscant with detrytus e096a4c (steps per request, a long
run less a short one):

| | before | after |
|---|---:|---:|
| ipd, small request | 61,300 | 42,643 (−30%) |
| ipd, big4 request | 1,244,546 | 788,981 (−37%) |
| whole system, small | 220,459 | 204,967 (−7%) |
| whole system, big4 | 3,139,323 | 2,688,633 (−14%) |

Almost all of it came from the first two changes. The alarm skip saved next
to nothing, because kernel steps per request barely moved. It stays because
it is correct and costs one field.

**Left for later.** `held::serve` and `Calls::earliest` still walk all 243
slots before each receive, now about 16% of ipd on big4. A compact index of
the slots in use would bound that walk the way `top` bounds the connections.
It waits for the next profile, after the work on server threads.
