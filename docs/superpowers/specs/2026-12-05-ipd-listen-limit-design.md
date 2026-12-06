# ipd: a limit on each listener's connections: design

## Intent

ipd holds 32 TCP connections for the whole machine (`NTCP`, since httpd
batch 2). Nothing stops one listening port from taking all of them: a
SYN to a listener takes any free entry. A burst at httpd can therefore
fill ipd and lock out sshd and telnetd, the way an admin gets in to see
what is wrong. This change gives every listener a limit on how many
connections its port may hold, so that the limits, not the burst,
decide who gets an entry.

Settled with Eelco, 2026-12-05.

## What exists (main at 87b7e07)

- `IP_LISTEN` (`include/layout.s`): `listen(port)`, port 1 to 65535 for
  the caller, in place of any it listened on, 0 stops; `E_BUSY` if
  another process listens there. One word. ipd keeps each process's
  port in `ports[NP]` (`user/rust/ipd/src/tcp.rs`, `listen`).
- A SYN with no connection (`tcp.rs`, `input`): if a process listens on
  its port, or it is to port 7 (the echo service), ipd takes a free
  entry (`alloc`) and answers SYN+ACK; with no free entry it drops the
  SYN and the client sends it again. A connection waiting to be accepted
  has `parent` set to the listener; `accept` clears it. An accepted
  connection keeps its `lport`, the listening port.
- An entry is free again only once both ends have closed and its
  descriptor is gone (`State::Free`); until then it holds its slot,
  whatever state it is in.
- trystd: `TcpListener::bind(addr)` sends `IP_LISTEN` with the port;
  dropping it sends 0. Users: httpd, sshd, telnetd, nc, and the test
  programs tcpthreads, tcpmany, tcptimeout; `tests/test_ip.py` calls
  `IP_LISTEN` from assembly.
- httpd can hold up to `workers` connections being served, `workers`
  more in its connection queue, and one in main's hand, all accepted:
  up to 49 at `workers=24`, more than ipd has.

## Goals

1. Every listener has a limit: the most connections its port may hold
   at once, accepted or not.
2. The limit is also a reservation: ipd keeps that many entries for the
   port even while it uses fewer, so nobody else can take them.
3. ipd never promises more than it has: a limit that would over-commit
   it is refused when the listener starts.
4. Outgoing connections and the echo service use only entries nobody
   has reserved.
5. httpd sets its limit from `workers`; sshd and telnetd get theirs by
   default; with the shipped services running, each always has room
   for its own limit.

## Non-goals

- A classic backlog (a limit on connections not yet accepted only).
  It would not stop httpd, which accepts eagerly (Eelco chose a total
  over a backlog).
- Limits per remote address, SYN cookies, or anything aimed at a
  hostile flood beyond keeping each port to its share.
- Reserving ipd's heap: an entry's rings are still taken from the heap
  the first time it is used; a reservation is of entries, and a machine
  too small to grow the heap still drops SYNs as now.
- Changing httpd's accept loop to accept only when a worker is free.

## Anti-goals

- **Breaking every caller of `IP_LISTEN`.** The one-word form must keep
  working, with a default.
- **A limit that leaks.** An entry counts until it is free; a
  connection that lingers closing still holds a slot and must still
  count, or a port can exceed its share by closing connections.
- **A reset storm.** Past the limit the SYN is dropped, not answered
  with a reset, so clients retry as they do when ipd is full.
- **No room left for outgoing connections.** Reservations may never
  cover every entry.

## Approaches

- **A. A backlog only** (connections waiting to be accepted, per
  listener). Cheap, but httpd's accepted connections still fill ipd.
- **B. A total per listener, as a cap.** Every connection on the port
  counts against its limit; past it the SYN is dropped. httpd can never
  take more than its cap, but caps can add up past 32, so a busy sshd
  can still crowd out telnetd.
- **C. A reserve.** ipd keeps a few entries for ports that hold none.
  No new API, blunt, and the reserve's size is a guess.
- **B with reservations (chosen).** B's per-listener limit, and ipd
  holds each limit back for its port even when idle. Strongest
  guarantee; idle reserved entries go unused, and `IP_LISTEN` can now
  fail for lack of room.

Eelco chose B, then reservations over plain caps.

## The design

### ipd: `IP_LISTEN` with a limit

`listen(port, limit)`: as now, and `limit` is the port's share: the
most connections it may hold, and the number ipd keeps for it.

- `limit` 0 means the default, `LISTEN_DEFAULT` = 4 (new in
  `include/layout.s`; my call: sshd and telnetd get four sessions each,
  small enough to leave room).
- Below 0: `E_INVAL`. A stop (`port` 0) ignores `limit`.
- `UNRESERVED` = 4 (new in `include/layout.s`, my call): entries no
  reservation may cover, for outgoing connections, the echo service and
  slack. The limits of all listeners together may be at most
  `NTCP - UNRESERVED` = 28. A `listen` whose limit would push the sum
  past that is refused with `E_NOSPC` (an existing name; the builder
  checks it reads right) and changes nothing; the caller keeps any port
  it listened on.
- Calling `listen` again replaces the port and limit, checked as if the
  old reservation were already gone. `listen(0)` and a process's end
  release its reservation; its connections still hold their entries
  until they are free, as ordinary used entries.

ipd keeps the limit beside the port (`limits[NP]` next to `ports[NP]`,
or a pair in one table: the builder's).

### ipd: counting and admission

A listener's **count** is the number of entries that are not `Free`,
whose `lport` is its port, that are not the echo service's and that
were not made by `IP_CONNECT` (`cpid` set). That covers connections
waiting to be accepted, accepted ones, and ones closing, each until its
entry is free. (My call: by `lport`, excluding outgoing ones, since a
listener may take a port an outgoing connection already uses.)

A listener's **held-back** entries are `limit - count`, at least 0. The
**reserved** total is the sum of every listener's held-back entries.

- A SYN for a listener is taken when its count is below its limit and
  a free entry exists. Its own held-back entries are its to use, so it
  needs no more than one free entry. At its limit the SYN is dropped.
- An outgoing connection (`IP_CONNECT`) or a SYN to the echo service
  is taken only when the free entries exceed the reserved total;
  otherwise the connect is `E_NOSPC` (as when the heap cannot grow) and
  the echo SYN is dropped.
- Counting walks the 32 entries and the listeners; no running counts
  to keep in step.

The echo service (port 7, nobody listening) has no limit of its own; it
lives in the unreserved entries. If a process listens on 7, its limit
applies and the echo service is gone, as now.

### trystd

- `TcpListener::bind(addr)` keeps sending one word, so it gets
  `LISTEN_DEFAULT`; it now fails with `E_NOSPC` if ipd has no room.
- New: `TcpListener::bind_with_limit(addr, limit: u32) -> io::Result<TcpListener>`,
  sending both words. 0 is the default.
- `IP.call` pads missing words with 0 (checked), so Rust callers of the
  one-word form pass 0.

### httpd

Main listens with `bind_with_limit`, the limit `2 * workers + 1`
(served, queued, one in main's hand) but at most 20 (my call: 20 + 4
for sshd + 4 for telnetd = 28, the most ipd will reserve). At the
default `workers=8` the limit is 17; from `workers=10` on it is 20, and
the queue then has fewer places than the workers would like, which only
means a connection waits in the client's retries rather than in
httpd's queue. A refused `listen` (no room) is fatal at start, said as
`httpd: listen: no space left` or as trystd words it, exit 1.

### sshd, telnetd, nc

They keep `bind`, so 4 each. With httpd, sshd and telnetd running, 28
are reserved and `nc -l` is refused for lack of room; that is the
reservation working, and docs/kernel.md says so.

### The machine's start order

svcd starts services in an order; whoever listens first reserves
first. With the shipped limits (17 or at most 20, 4, 4) they always
fit, whatever the order. A local change that over-commits is refused
at the listener that starts last, which exits 1 and shows in
`svctl ls stopped`.

### Docs

`include/layout.s` (`IP_LISTEN`'s comment, `LISTEN_DEFAULT`,
`UNRESERVED`), docs/kernel.md (The network: limits, reservations,
admission, `E_NOSPC`; Services: httpd's limit, what `nc -l` gets when
the services hold the reservable entries), CONTEXT.md (the decision:
reservations over caps, backlog and a blunt reserve, and the numbers),
and a dated correction to the batch 2 entry ("a burst can take all
32").

## Costs to measure and record

ipd's size before and after; that a SYN past the limit costs only the
count (a walk of 32 entries).

## Left to the builder

- The table layout, names, and where counting and admission live.
- `tests/test_ip.py`'s assembly `ip_call` loads only the words given,
  so a one-word `IP_LISTEN` there passes whatever is in the second
  argument register: make those call sites pass 0 explicitly (or have
  `ip_call` pad), so the default never depends on chance.
- Tests from inside, per AGENTS.md, at least:
  - a listener with limit 2 takes two connections; a third client
    cannot connect while both are open (accepted or not), and can once
    one has closed and its entry is free;
  - a reservation holds while idle: with a listener of limit L and
    another of limit M where L + M = 28, outgoing connections get at
    most 4 entries (the fifth connect is `E_NOSPC`), and a SYN to each
    listener is still taken;
  - `listen` with a limit that over-commits is `E_NOSPC` and leaves the
    caller's earlier port and limit as they were; `listen(port, -1)` is
    `E_INVAL`; `listen(0, -1)` stops;
  - stopping releases the reservation (a refused `listen` elsewhere
    then succeeds);
  - one-word `listen` gets 4;
  - httpd at `workers=1` (limit 3) takes no fourth connection while
    another listener still accepts.
  Test machines provision ipd's heap for 8 entries by default
  (`tests/kernel.py`, `IPD_DEFAULT_CONNECTIONS`) and each loopback
  connection takes two (only the listener's side counts); size tests
  or `ram_pages` to match.

## Note, 2026-12-06: `out` marks outgoing entries

Counting above says outgoing entries are those "made by `IP_CONNECT`
(`cpid` set)". `connect` clears `cpid` once the connection's descriptor
is open, so an open outgoing connection would have counted against a
listener on its port. The builder marks them with `Tcb.out`, set in
`connect` and never cleared until the entry is free, and counting reads
that, not `cpid`.
