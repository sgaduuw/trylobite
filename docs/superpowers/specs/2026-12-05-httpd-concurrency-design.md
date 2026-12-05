# httpd, second batch: more than one client, timeouts, HTTP/1.1: design

## Intent

httpd (batch 1, `docs/superpowers/specs/2026-12-03-httpd-design.md`)
serves static files correctly, but one connection at a time and with no
timeout: a client that connects and sends nothing, or stops reading a
reply, holds the server for ever, and everyone else waits behind it. It
is to serve the detrytus and trylobite site behind a caching TLS proxy
on coruscant. This batch makes httpd serve several clients at once,
cut off clients that stall, and speak HTTP/1.1 with persistent
connections, so that the proxy can reuse its connections and one slow
party cannot take the site down.

Settled with Eelco, 2026-12-05.

## What exists (main at fb1b950)

- `sbin/httpd.rs`, 367 lines: one loop in main, `accept` then
  `serve`, nothing concurrent. A request head is read with blocking
  reads, up to `HEAD_MAX` (4,096). Every reply is `HTTP/1.0` with
  `Connection: close`. A file goes out in `CHUNK` (19,629) byte pieces
  from a buffer on main's stack. Each request is logged on standard
  error in the Combined Log Format (`httpd: FROM - - [TIME] "LINE"
  STATUS BYTES "REFERER" "USER-AGENT" host=HOST`), built in a `String`
  and written with one `eprint!`.
- `lib/rust/tryhttp`: the I/O-free parts (path cleaning, request
  parsing, content types, dates, the vhost config), host tests in CI.
- trystd: `thread::spawn` and `Builder` (a thread's stack is a heap
  block of `DEFAULT_STACK`, 16,384 trytes, that does not grow);
  `sync::{Mutex, Condvar, Arc}` over the kernel's futex; no channel.
  `eprint!` takes the process-wide `OUT` lock and writes a line in one
  `write`, so lines from threads never interleave, but each waits on
  the console. `TcpStream` has no timeout; only `UdpSocket` has
  `set_read_timeout_ticks`. `io::ErrorKind::TimedOut` maps `E_TIMEDOUT`.
- ipd (`user/rust/ipd`): `NTCP` = 8 connections for the whole machine,
  accepted or waiting, shared with sshd, telnetd and outgoing
  connections. Each takes two rings of `TBUF` (4 pages) from ipd's heap
  the first time its entry is used, kept for the entry's next
  connection. A SYN to a listener when no entry is free, or the heap
  cannot grow, is dropped. Calls wait as held calls, one per calling
  thread (`held.rs`, keyed by the caller's number), so several threads
  of one process can each wait in a read, write or accept. A read waits
  for data for ever. A write into a closed window waits for ever too:
  probing a closed window does not count as a try. The held-call
  table is keyed by the caller's thread number, and so are a listener
  (`ports[me]`) and an accept: a listen and its accepts must come from
  the same thread. The module comments in `tcp.rs` and `held.rs` still
  say "one per process"; they follow the code, which this batch relies
  on.
- `iocall(fd, op, x, y)`: `IO_READ` and `IO_WRITE` use both words for
  the buffer and its length, so a time limit cannot ride on them. The
  kernel refuses an op below `IO_FIRST` (−6) with −10.

## Goals

1. **Several clients at once.** A fixed pool of handler threads.
2. **No handler waits on the console.** One logger thread writes the
   log; handlers hand it lines.
3. **Stalled clients are cut off.** A read or write that waits too long
   fails, and the handler closes the connection.
4. **HTTP/1.1 and persistent connections.** The proxy can send request
   after request on one connection.
5. **Room in ipd.** 32 TCP connections for the machine instead of 8.

## Non-goals (later)

- `Range`, `ETag`, chunked replies (every reply has a length), request
  bodies beyond discarding them, `Expect: 100-continue` (GET and HEAD
  carry no body worth waiting for).
- A reload on SIGHUP; TLS; compression; anything dynamic.
- Timeouts for the other daemons (sshd, telnetd). They get the trystd
  call and can take it up on their own.
- A channel type in trystd for everyone. httpd's queue lives in httpd
  until a second user wants it.

## Anti-goals

- **A stuck console that stalls requests.** Logging must never block a
  handler: a full log queue drops the line and counts it (Eelco's
  decision).
- **Idle connections that starve new ones.** A persistent connection
  that sits idle must give way when a new one is waiting.
- **A slow client that holds a handler for ever,** in either direction.
- **A shutdown that loses log lines.** `-n COUNT` ends only after the
  logger has written everything queued, since the tests read the log.

## Approaches

How httpd hands connections to its threads:

- **A. Every worker accepts for itself.** N threads each loop on
  `accept` on the shared listener. Least code, but a worker that holds
  an idle persistent connection is not accepting, and it leans on ipd
  holding several accepts from one process at once.
- **B. A thread per connection, capped.** Main accepts and spawns a
  thread per connection up to the cap. Simple, but every connection
  pays a spawn and a 16,384-tryte stack from the heap, and the stacks
  churn the heap.
- **C. One acceptor and a fixed pool (chosen).** Main accepts and
  pushes the connection on a bounded queue; N long-lived workers take
  connections from it and keep each until it closes or idles too long.
  The queue type is the logger's too. When connections wait, a worker
  holding an idle persistent connection lets it go and takes one.

Eelco chose C.

## The design

### ipd: 32 connections

`NTCP` goes from 8 to 32 (Eelco's number). Rings are already taken
lazily from the heap, so ipd grows only to the most connections open at
once: up to 32 × 2 × 4 pages, 256 pages of heap, with every entry in
use. The `NTCP <= NHANDLE` (243) assertion still holds. Anything that
sizes a table by `NTCP` follows; nothing else changes. docs/kernel.md
(The network) says 32.

### ipd and the kernel: a time limit on a connection

A new generic operation, `IO_TIMEOUT` (−7), and `IO_FIRST` moves to −7:

`iocall(fd, IO_TIMEOUT, read_ticks, write_ticks)`: from now on, a read
on this connection that waits `read_ticks` without any data, or a write
that waits `write_ticks` without any of it going in, answers
`E_TIMEDOUT`; 0 waits for ever, as now (the default); below 0 is
`E_INVAL`. The limit belongs to the connection, not the descriptor or
the caller, so every thread and every `dup` sees the same one.

- A timed-out read takes nothing and leaves the connection as it was:
  a later read can still succeed (std's semantics for a read timeout).
- A write's limit measures progress: it starts again each time part of
  the write goes in, so a client that keeps draining is not cut off.
- `E_TIMEDOUT` already means a connection whose retransmissions gave
  up; a caller cannot tell the two apart and need not: either way httpd
  closes.
- A timed-out write answers how much went in, as a write that fails
  part way does now, or `E_TIMEDOUT` if none did; the connection stays
  open.
- The deadline is set when the call is held and cleared when it is
  answered. ipd's single alarm already serves the earliest of the
  connections' `dead` times (`Tcp::earliest`); held calls' deadlines
  join that. The timer pass answers those whose time has come.
- A server that does not know `IO_TIMEOUT` (the file server, pipes,
  the console) answers `E_INVAL`, as for any operation it does not
  take.
- layout.s, the kernel's op check, docs/kernel.md (System calls, The
  network) and trystd's `sys` constants follow.

Why both directions (my call): a client that stops reading keeps the
window closed, and a closed window is waited for for ever. Without a
write limit, one such client holds a worker for good.

### trystd: timeouts on a TcpStream

`TcpStream::set_read_timeout(Option<Duration>)` and
`set_write_timeout(Option<Duration>)`, as std's: `Some(Duration::ZERO)`
is `InvalidInput`, `None` waits for ever. A tick is a microsecond, so a
`Duration` becomes ticks, rounded up, at most `i32::MAX` ticks (about
35 minutes; longer is `InvalidInput`). Each call sends `IO_TIMEOUT`
with both limits, so the stream keeps the other one it last set. A
read or write that times out is an `io::Error` of kind `TimedOut`.

### httpd: threads

```
main ──accept──▶ [ connection queue ]──▶ worker 1 … worker N
                                              │
                         log lines ──▶ [ log queue ] ──▶ logger ──▶ stderr
```

- **Main** reads the config, binds, prints its URL as now, starts the
  logger and the workers, then loops: `accept`, set both timeouts on
  the stream, push `(stream, from)` on the connection queue. When the
  queue is full, main waits for room, so the next connections wait in
  ipd, not in httpd's memory. The connection queue holds `workers`
  entries (my call).
- **A worker** loops: take a connection, serve requests on it until it
  closes, then take the next. Each worker owns one `CHUNK` buffer on
  the heap, allocated once. The buffer moves off the stack because a
  thread's stack is a fixed 16,384 trytes and `CHUNK` is 19,629. The
  stack size stays the default unless the measured need says
  otherwise.
- **The logger** loops: wait for lines, take all that are queued, write
  them. If any were dropped since its last write, it first writes
  `httpd: N log lines dropped`. It is the only thread that writes
  request lines to standard error. Start-up messages, before the
  threads, still go straight to standard error.
- **The queue**, one generic type in httpd used twice: a `Mutex` over a
  `VecDeque` with a bound, and a `Condvar` (or two). `push` waits for
  room (the connection queue); `try_push` gives the item back when full
  (the log queue, which then counts the drop); `pop` waits for an item;
  and a way to tell waiting takers that no more will come, for the end.
  The log queue holds 256 lines (my call; Eelco said a few hundred).
- **The end, with `-n COUNT`**: COUNT counts answered requests over all
  workers, every reply that is logged (400, 408, 431 too). A worker
  claims a number from an atomic counter when a head has arrived,
  before answering; a claim past COUNT closes the connection
  unanswered and unlogged, so exactly COUNT are served however the
  workers race. Main cannot be woken from its accept (ipd's held
  accept has no limit, and nothing else ends it), so the end is the
  workers' to drive, not main's: after the COUNTth reply, that worker
  closes the connection queue; each worker finishes its connection and
  stops; the last one to stop closes the log queue and waits for the
  logger to drain it, then calls `process::exit(0)`, which ends every
  thread, main's accept with it (docs/kernel.md, Threads). (My call: no
  ipd or kernel work just to end a test server.) Without `-n`,
  httpd runs until killed; a kill loses whatever the log queue held,
  which is accepted (svcd stops it with a signal).
- An accept error is fatal, as now: main exits 1.

### httpd: a connection

A worker serves requests on a connection in a loop:

1. **Wait for a request head.** On a kept connection, the wait for the
   head's first byte is `keepalive`; the first request's head, and any
   head once its first byte has come, has `timeout` in all, a deadline
   for the whole head, not for each read: before each read the worker
   sets the read limit to what is left of it. So a client trickling a
   byte at a time is still cut off after `timeout` (my call: the
   slow-client anti-goal). `keepalive=0` still gives the first request
   `timeout`, then closes after its reply. Bytes already
   read past the previous request (a pipelined request) count as the
   start of this head. Silence until the limit: close, no reply, no
   log line. A partial head when the limit hits: close, no reply, and a
   log line with status 408 and `-` bytes (my call: the request never
   got an answer, but the log says why the connection went).
2. **Parse and answer** as batch 1 does, with the HTTP/1.1 rules below.
3. **Decide whether to keep the connection.** It closes after the reply
   when any of these hold:
   - the request was `HTTP/1.0` (my call: the proxy speaks 1.1, and
     1.0 keep-alive is a separate dialect);
   - the request said `Connection: close`;
   - the reply was 400, 408 or 431 (the stream may be out of step);
   - the request had a body that could not be skipped (below);
   - httpd is ending (`-n`);
   - the connection queue is not empty: another client is waiting, so
     this one goes (my call, the "idle connections give way" rule at
     its cheapest point).
   A reply that will be followed by a close says `Connection: close`;
   one that keeps the connection says nothing (persistence is 1.1's
   default).
4. **While waiting for the next head on a kept connection,** a worker
   checks the connection queue at least once a second (by reading with
   a one-second read timeout and counting toward `keepalive`). When a
   connection is waiting, it closes the idle one and takes the waiting
   one. So an idle connection gives way within about a second.

A write that makes no progress for `timeout` ends the connection: the
reply is cut short and logged with what was sent. A client that keeps
reading, however slowly, is served to the end (my call: the caching
proxy in front reads fast, and a deadline on a whole reply would cut
off a large file on a slow link).

### HTTP/1.1

- Replies are `HTTP/1.1`.
- A 1.1 request with no `Host`, or with more than one, is 400 (RFC
  9112 3.2). An absolute-form target still overrides `Host`. A 1.0
  request without `Host` still gets the default root.
- The request version must be `HTTP/1.0` or `HTTP/1.1`; any other
  `HTTP/1.x` is answered as 1.1, anything else is 400. (My call: RFC
  9112 2.3 lets a server answer a higher minor version with its own.)
- **Request bodies.** A request with `Transfer-Encoding` gets 501 and
  the connection closes (RFC 9112 6.1 lets a server refuse a coding it
  does not know; GET has no use for a chunked body). A request with
  both `Transfer-Encoding` and `Content-Length` is 400 and closes. A
  `Content-Length` that does not parse, or two that differ, is 400 and
  closes. A valid `Content-Length` on GET, HEAD or any other method is
  read and discarded after the reply is sent, up to 65,536 bytes; more
  than that, the connection closes instead of reading it (my call).
- **405** keeps `Allow: GET, HEAD`, and its body is discarded as above,
  so the connection can go on.
- **Pipelining.** Requests are answered in order, one at a time; bytes
  of the next request read along with this one are kept for it.
- `Content-Length` stays on every reply, so no reply needs chunked
  encoding.
- `Date`, `Last-Modified`, `304`, `301`, the content types and the path
  rules are as batch 1 has them.

### Configuration

New keys in the service file, alongside `wwwroot` and `vhost.*`, read
by `tryhttp::config` (my calls, Eelco saw and did not object):

| Key | Default | Meaning | Allowed |
|---|---|---|---|
| `workers` | 8 | handler threads | 1 to 24 |
| `timeout` | 10 | seconds to wait for a first request head, and for a write to make progress | 1 to 600 |
| `keepalive` | 5 | seconds an idle persistent connection is kept | 0 to 600; 0 closes after every reply |

A value that is not a whole number in range refuses the config at
start (exit 1, saying which key), as a bad vhost does. 24 workers at
most leaves 8 of ipd's 32 connections for sshd, telnetd and outgoing
connections. The shipped `usr/share/svc/httpd` lists the three,
commented, with their defaults.

Corrected 2026-12-05: the claim that 24 workers leave 8 of ipd's 32
connections for others is false. Served, queued (the queue holds
`workers`) and the one main holds can want 49 entries, and ipd has no
per-listener backlog cap (a SYN takes any free entry), so under a burst
httpd can hold all 32 at any worker count. A per-listener backlog cap in
ipd is later work.

### Logging

- One line per request, the batch 1 Combined Log Format, unchanged. A
  connection that carries five requests logs five lines.
- A 408 for a partial head is logged as above; a connection that closes
  silent before any byte is not logged.
- `httpd: N log lines dropped` when the queue overflowed, before the
  next line the logger writes.
- The "500 for an odd error" path, which logs the escaped path, goes
  through the log queue too.

## Costs to measure and record

- httpd's size in trytes and pages before and after (CONTEXT.md).
- httpd's heap with N workers: stacks, CHUNK buffers, head buffers,
  the queues. Say what 8 and 24 workers cost.
- ipd's size, and its heap with 32 connections open.
- That a read timeout costs no extra wakeups while nothing waits (an
  idle machine stays idle: the alarm is set only for a held call with
  a limit).

## Left to the builder

- First in the plan, before httpd builds on it: a test from inside of
  several threads of one process each blocked in a read on its own
  connection at once, all answered, to prove the per-thread held
  calls this design leans on.
- The shape of the new request fields in tryhttp (version,
  `Connection`, `Content-Length`, `Transfer-Encoding`), and an error
  type for `parse_request` that tells 400 from 501.
- Test sizes: a test machine is small, and every open connection takes
  8 pages of ipd's heap, so "more than 8 at once" means 10 to 12, not
  32. A full 32 needs 256 pages, which the default 59,049-page machine
  has many times over.
- Names and the exact API of the queue, the timeout plumbing in ipd
  (where the deadline lives, how the timer pass finds it), and the
  order of the commits.
- Whether the one-second idle check reads with a short timeout or
  something cleaner, as long as an idle connection gives way within
  about a second and costs nothing while the queue is empty.
- Tests from inside, per AGENTS.md, at least:
  - two clients at once: one connects and sends nothing, the other is
    served at once;
  - a client that sends a partial head is cut off after `timeout`,
    logged 408;
  - two requests on one connection, both answered, two log lines;
  - two pipelined requests in one write, answered in order;
  - `Connection: close` and an `HTTP/1.0` request each close after the
    reply;
  - a 1.1 request with no `Host` is 400;
  - `Transfer-Encoding` is 501 and closes; a small GET body is skipped
    and the connection goes on;
  - with `workers=1`, an idle persistent connection gives way to a new
    one within a couple of seconds;
  - more than 8 connections at once succeed (ipd's new limit);
  - `IO_TIMEOUT` on a connection: a read times out with `E_TIMEDOUT`
    and a later read still gets data; a value below 0 is `E_INVAL`;
    `IO_TIMEOUT` on a file is `E_INVAL`;
  - `workers`, `timeout` or `keepalive` out of range refuses the config;
  - `-n 3` over two connections serves three requests, logs three
    lines, exits 0.
  A dropped-log-line test would need a console slower than httpd; leave
  it to a host test of the queue if one can be had, else note it.
- trystd host tests for the `Duration` to ticks conversion; tryhttp
  host tests for the new keys and the version and body rules that are
  I/O-free.
- Docs: httpd's module comment and docs/kernel.md (Services: httpd;
  The network: 32 connections and `IO_TIMEOUT`; System calls), README
  if it names httpd's limits, CONTEXT.md for measurements.
