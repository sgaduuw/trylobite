# httpd, second batch: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** httpd serves several clients at once from a fixed pool of threads, logs through one logger thread, cuts off stalled clients with read and write timeouts, and speaks HTTP/1.1 with persistent connections; ipd holds 32 TCP connections.

**Architecture:** ipd gets `NTCP` = 32 and a per-connection time limit, set by a new generic `IO_TIMEOUT` operation, which trystd exposes as `TcpStream::set_read_timeout` / `set_write_timeout`. tryhttp learns the request's version, `Connection`, `Content-Length` and `Transfer-Encoding`, refusals with their status, and the `workers`, `timeout` and `keepalive` keys. httpd becomes one acceptor (main), N workers fed by a bounded connection queue, and a logger fed by a bounded log queue that drops and counts when full.

**Tech Stack:** Rust `no_std` + alloc over trystd (ipd, kernel crate, httpd, tryhttp); Python pytest boot tests (`tests/kernel.py`); in-OS test programs under `tests/*.rs` built onto the disk with `bin_disk(programs=...)`.

**Spec:** `docs/superpowers/specs/2026-12-05-httpd-concurrency-design.md`

## Global Constraints

- trylobite `AGENTS.md` is binding: failures are negative names from `include/layout.s`, never bare −1; messages `httpd: what: why`; exit 1 when something failed, 2 for bad arguments; a change to kernel, server protocol or system calls updates docs/kernel.md in the same branch; record sizes in CONTEXT.md.
- No em-dashes anywhere (code, comments, docs, commits).
- Every commit ends `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- `NTCP` = 32. `IO_TIMEOUT` = −7; `IO_FIRST` becomes −7. `iocall(fd, IO_TIMEOUT, read_ticks, write_ticks)`: 0 waits for ever (default), below 0 is `E_INVAL`, a limit passed is `E_TIMEDOUT`. A tick is a microsecond.
- A timed-out read takes nothing and leaves the connection usable. A write's limit restarts each time part of it goes in; a timed-out write answers how much went in, or `E_TIMEDOUT` if none did.
- trystd: `Some(Duration::ZERO)` is `InvalidInput`; a `Duration` becomes ticks rounded up; more than `i32::MAX` ticks is `InvalidInput`.
- Keys: `workers` default 8, allowed 1 to 24; `timeout` default 10 (seconds), 1 to 600; `keepalive` default 5 (seconds), 0 to 600. Out of range or not a whole number refuses the config at start, exit 1, naming the key.
- Connection queue holds `workers` entries; log queue holds 256 lines; overflow line `httpd: N log lines dropped`, written before the next line.
- Replies are `HTTP/1.1`. A reply followed by a close carries `Connection: close`; a kept one carries no Connection header.
- Close after the reply when: request `HTTP/1.0`; `Connection: close`; reply 400, 408 or 431; a body over 65,536 bytes; httpd ending (`-n`); the connection queue not empty.
- `Transfer-Encoding` present: 501, close. Both `Transfer-Encoding` and `Content-Length`: 400, close. Bad or conflicting `Content-Length`: 400, close. Valid `Content-Length` up to 65,536: read and discarded after the reply.
- A 1.1 request with no `Host` or two `Host` headers: 400. `HTTP/1.0` and `HTTP/1.1` accepted; other `HTTP/1.x` answered as 1.1; anything else 400.
- `timeout` is a deadline for a whole request head (and for each write's progress); `keepalive` is the wait for a kept connection's next first byte. An idle kept connection gives way within about a second when a connection waits.
- Partial head at the deadline: close, log status 408 with `-` bytes. Silent connection: close, no log line.
- `-n COUNT` counts answered requests (every logged reply); exactly COUNT; the last worker drains the logger and calls `process::exit(0)`.
- Log line format is batch 1's Combined Log Format, unchanged.
- Before every commit: `uv run ruff check tests tools`, `uv run ruff format --check tests tools`, the touched Rust crate's `cargo test` where it has host tests, and the task's pytest file(s). Judge each by exit status, never through a pipe.

## Review Focus

1. **A client that closes before reading its reply, on a kept connection.** The worker's write fails; it drops the connection, logs what was sent, and serves the next client. Pinned in Task 6, `test_httpd_survives_a_client_that_leaves`.
2. **Bytes of the next request read along with this one.** A pipelined head that arrives in the same read as the previous one, whole or in part, is kept, not dropped. Pinned in Task 6, `test_httpd_pipelined_requests_in_order` (three requests in one write).
3. **`-n` racing workers.** Two connections at once with `-n 3`: exactly three replies and three log lines, exit 0, no hang. Pinned in Task 5, `test_httpd_count_over_two_connections`.
4. **`Connection` header in odd case or as a list.** `connection: Close`, `Connection: keep-alive, close` both close. Pinned in Task 4's host tests.
5. **An `HTTP/1.0` request that asks for keep-alive.** `Connection: keep-alive` on 1.0 still closes and the reply says `Connection: close`. Pinned in Task 6, `test_httpd_closes_for_http10_and_close`.

---

### Task 1: Prove per-thread held calls in ipd

The design relies on several threads of one process each waiting in a read at once. Prove it before anything builds on it. If the test cannot be made to pass without changing ipd's call model, stop and report BLOCKED.

**Files:**
- Create: `tests/tcpthreads.rs`
- Create: `tests/test_tcp_threads.py`
- Modify: `user/rust/ipd/src/held.rs` (module comment), `user/rust/ipd/src/tcp.rs` (module comment, "Calls wait as held calls" paragraph)

**Interfaces:**
- Produces: nothing used later but the confidence; `tests/tcpthreads.rs` stays as a regression test.

- [ ] **Step 1: Write the test program `tests/tcpthreads.rs`.** One process: main binds a `TcpListener` on port 7070 of 10.0.0.2 and spawns 3 client threads, each `TcpStream::connect(("10.0.0.2", 7070))` and then `read` a reply; main accepts all 3 (accept and listen both on main), then writes `"to N\n"` to the connections in reverse order of acceptance (3, 2, 1), each client thread checks it got its own text and returns it; main joins and prints the three texts one per line in client order, then `ok`. Then a second phase in the other direction: 3 server-side threads each blocked in `read` on an accepted connection while main writes from the client streams in reverse order. Exit 0.

- [ ] **Step 2: Write `tests/test_tcp_threads.py::test_threads_wait_in_reads_at_once`** booting `shell.s` with `bin_disk(programs=(ROOT / "tests/tcpthreads.rs",))`, `link="loop"`, typing `tcpthreads`, asserting exit code 0 and the console contains `to 1`, `to 2`, `to 3` in client order and `ok` twice.

- [ ] **Step 3: Run it.** `uv run pytest tests/test_tcp_threads.py -v`. Expected: PASS. If it hangs or fails, diagnose ipd (`held.rs` is keyed by `m.from`, the caller's thread number); a fix that keeps one held call per thread is in scope, a change to the call model is BLOCKED.

- [ ] **Step 4: Correct the module comments** in `held.rs` and `tcp.rs`: held calls are one per calling thread (its slot number), and a listener and its accepts are keyed by the thread that listened.

- [ ] **Step 5: Commit** `ipd: test threads of one process waiting in reads at once`.

---

### Task 2: ipd holds 32 connections

**Files:**
- Modify: `user/rust/ipd/src/tcp.rs:56` (`NTCP`), any table sized by `NTCP` that does not follow the constant
- Modify: `docs/kernel.md` (The network: "up to eight connections" becomes 32; the heap note: up to 256 pages with all 32 open)
- Test: `tests/test_tcp_threads.py` (or `tests/test_net.py` if it fits better there)

**Interfaces:**
- Produces: `tcp::NTCP == 32`.

- [ ] **Step 1: Write `test_more_than_eight_connections_at_once`**: a test program (extend `tests/tcpthreads.rs` with an argument `many N`, or a new `tests/tcpmany.rs`) that listens on 7071, opens 6 loopback connections from one process and accepts all 6 before closing any (12 entries in ipd, since each loopback connection is two), writes a byte on each and reads it back, prints `ok 6`. Boot with `ram_pages=729` (each entry in use takes 8 pages of ipd heap). Assert exit 0 and `ok 6`.

- [ ] **Step 2: Run it.** Expected: FAIL today (the 5th connection's SYN is dropped; the connect times out).

- [ ] **Step 3: Set `NTCP` to 32** and check every `const _: () = assert!` and table that depends on it.

- [ ] **Step 4: Run** the new test and `uv run pytest tests/test_net.py tests/test_ip.py tests/test_httpd.py -q`. Expected: all PASS.

- [ ] **Step 5: Update docs/kernel.md**, The network, and commit `ipd: 32 TCP connections`.

---

### Task 3: `IO_TIMEOUT`: a time limit on a connection's reads and writes

**Files:**
- Modify: `include/layout.s` (`IO_TIMEOUT, -7` after `IO_WINSIZE`, `IO_FIRST, -7`, with comments in the file's style)
- Modify: `kernel/rust/trykern/src/desc.rs:155` only if it does not already follow `IO_FIRST` from layout (it reads the constant; check)
- Modify: `user/rust/ipd/src/lib.rs` (dispatch `IO_TIMEOUT` to `tcp::io`), `user/rust/ipd/src/tcp.rs` (limits on `Tcb`, deadlines on held calls, `earliest` and `timers` include them), `user/rust/ipd/src/held.rs` (a held read or write carries its deadline; a partial write re-arms it)
- Modify: `lib/rust/trystd/src/net.rs` (`TcpStream` timeouts)
- Modify: `docs/kernel.md` (System calls: the `IO_` list; The network: `IO_TIMEOUT`)
- Create: `tests/tcptimeout.rs`, `tests/test_tcp_timeout.py`

**Interfaces:**
- Consumes: `tcp::NTCP` (Task 2).
- Produces:
  - `sys::IO_TIMEOUT: i32 = -7` (generated from layout.s by trystd's build.rs).
  - `impl TcpStream { pub fn set_read_timeout(&self, d: Option<Duration>) -> io::Result<()>; pub fn set_write_timeout(&self, d: Option<Duration>) -> io::Result<()>; pub fn read_timeout(&self) -> io::Result<Option<Duration>>; pub fn write_timeout(&self) -> io::Result<Option<Duration>>; }` The stream keeps both limits (two `Cell<u32>` ticks fields, 0 for none) and every set sends `IO_TIMEOUT` with both.
  - `pub(crate) fn ticks_of(d: Option<Duration>) -> io::Result<u32>` in net.rs: `None` is 0, zero is `InvalidInput`, round up to whole microseconds, over `i32::MAX` is `InvalidInput`.
  - A timeout surfaces as `io::ErrorKind::TimedOut`.

- [ ] **Step 1: Host tests for `ticks_of`** in trystd (`cargo test` in `lib/rust/trystd`): `None -> 0`; `Duration::from_nanos(1) -> 1`; `Duration::from_micros(1500) -> 1500`; `Duration::from_secs(10) -> 10_000_000`; `Duration::ZERO -> InvalidInput`; `Duration::from_micros(i32::MAX as u64 + 1) -> InvalidInput`. Run; expected FAIL (no function).

- [ ] **Step 2: Write `tests/tcptimeout.rs`**, one process, loopback port 7072, printing one line per check:
  - `read`: client sets a 200 ms read timeout, reads: `TimedOut` (print `read timed out`); then the server writes `x`, the client reads it (print `read after: x`).
  - `write`: server never reads; client sets a 300 ms write timeout and writes 400,000 bytes in one `write`: `Ok(n)` with `0 < n < 400_000` (print `write partial`), the next `write` is `TimedOut` (print `write timed out`).
  - `raw`: `stream.as_fd().iocall(sys::IO_TIMEOUT, -1, 0)` is `E_INVAL` (print `negative refused`); the same on an open file is `E_INVAL` (print `file refused`).
  - `none`: `set_read_timeout(None)` after a limit, then the server writes after 500 ms: the read gets it (print `none waits`).
  Ends `ok`, exit 0.

- [ ] **Step 3: Write `tests/test_tcp_timeout.py::test_io_timeout`** booting with that program, `link="loop"`, asserting each printed line and `ok`, exit 0. Run; expected FAIL.

- [ ] **Step 4: Implement.** layout.s first (trystd and the kernel take constants from it); ipd: `IO_TIMEOUT` sets the connection's two limits (below 0: `E_INVAL`); holding a read or write with a limit sets its deadline to now plus the limit; a write that makes progress sets it again; `Tcp::earliest` includes held deadlines so the single alarm covers them; the timer pass answers each held call whose deadline passed with `E_TIMEDOUT` (a write with some in answers that count instead) and forgets it. No alarm is set for calls without a limit. trystd: the four `TcpStream` methods over `ticks_of`.

- [ ] **Step 5: Run** `cargo test` in `lib/rust/trystd`, `uv run pytest tests/test_tcp_timeout.py tests/test_tcp_threads.py tests/test_net.py tests/test_ip.py tests/test_httpd.py -q`. Expected: PASS.

- [ ] **Step 6: Docs and commit.** docs/kernel.md System calls (the `IO_` operations) and The network (`IO_TIMEOUT`, what a timeout does to a read and a write, that it belongs to the connection). Commit `ipd, trystd: IO_TIMEOUT, read and write time limits on a connection`.

---

### Task 4: tryhttp: HTTP/1.1 request fields, refusals, the new keys

**Files:**
- Modify: `lib/rust/tryhttp/src/request.rs`, `lib/rust/tryhttp/src/config.rs`
- Test: their `#[cfg(test)]` modules

**Interfaces:**
- Produces:
  - `pub enum Version { Http10, Http11 }`
  - `Request` gains `pub version: Version`, `pub close: bool` (a `Connection` header whose comma-separated tokens include `close`, ASCII case ignored), `pub content_length: Option<u64>`.
  - `impl Request { pub fn keep_alive(&self) -> bool }`: `version == Http11 && !close`.
  - `pub enum Refusal { Malformed, NoHost, TwoHosts, BadLength, LengthAndEncoding, Encoding }` with `pub fn status(&self) -> u16` (`Encoding` 501, all others 400) and `Display`.
  - `pub fn parse_request(head: &[u8]) -> Result<Request<'_>, Refusal>` (was `Option`).
  - `Config` gains `pub workers: usize`, `pub timeout: u32`, `pub keepalive: u32` (seconds).
  - `ConfigError::BadNumber { key: String, min: u32, max: u32 }`, displayed `KEY: not a whole number from MIN to MAX`.

- [ ] **Step 1: Host tests, request.rs:**
  - `GET / HTTP/1.1` with `Host: a`: `version == Http11`, `keep_alive()`.
  - `HTTP/1.0` without Host: `Ok`, `version == Http10`, `!keep_alive()`.
  - `HTTP/1.1` without Host: `Err(NoHost)`; with an absolute-form target and no Host: `Err(NoHost)`; two Host lines: `Err(TwoHosts)`.
  - `HTTP/1.7` with Host: `Ok`, `Http11`. `HTTP/2.0`: `Err(Malformed)`. `HTTP/1.1x`: `Err(Malformed)`.
  - `connection: Close` and `Connection: keep-alive, close`: `close`. `Connection: keep-alive`: `!close`. `Connection: closed`: `!close`.
  - `Content-Length: 12`: `Some(12)`. `Content-Length: 12` twice: `Some(12)`. `12` and `13`: `Err(BadLength)`. `abc`, `-1`, `+5`, empty: `Err(BadLength)`.
  - `Transfer-Encoding: chunked`: `Err(Encoding)`, `status() == 501`. With `Content-Length` too: `Err(LengthAndEncoding)`, 400.
  - Existing tests move from `Option` to `Result`.
  Run `cargo test` in `lib/rust/tryhttp`; expected FAIL.

- [ ] **Step 2: Host tests, config.rs:** no keys: `workers 8, timeout 10, keepalive 5`. `workers=24` ok, `workers=25`, `workers=0`, `workers=x`, `workers=` and `workers= 3` each `BadNumber { key: "workers", min: 1, max: 24 }`. `timeout=600` ok, `timeout=0` refused (1 to 600). `keepalive=0` ok, `keepalive=601` refused. Display of one refusal.

- [ ] **Step 3: Implement** both. `Refusal` order of checks: request line and version (`Malformed`), then `Transfer-Encoding` with `Content-Length` (`LengthAndEncoding`), then `Transfer-Encoding` (`Encoding`), then `Content-Length` (`BadLength`), then Host (`TwoHosts`, `NoHost`).

- [ ] **Step 4: Fix the one caller** in `sbin/httpd.rs` so the tree builds: an `Err(r)` answers `r.status()` with the batch 1 error reply and closes. Run `cargo test` in `lib/rust/tryhttp` and `uv run pytest tests/test_httpd.py -q`. Expected: PASS (existing tests send `HTTP/1.0`).

- [ ] **Step 5: Commit** `tryhttp: HTTP/1.1 version, Connection, Content-Length, refusals; workers, timeout, keepalive keys`.

---

### Task 5: httpd: acceptor, worker pool, logger thread, `-n` end

Still one request per connection and `Connection: close` in this task; Task 6 adds keep-alive.

**Files:**
- Modify: `sbin/httpd.rs`
- Test: `tests/test_httpd.py`

**Interfaces:**
- Consumes: `Config::{workers, timeout, keepalive}` (Task 4); `TcpStream::set_read_timeout`, `set_write_timeout` (Task 3).
- Produces (inside httpd, used by Task 6):
  - `struct Queue<T> { .. }` over `Mutex<(VecDeque<T>, bool /* closed */)>` and `Condvar`s, with `fn new(bound: usize) -> Queue<T>`, `fn push(&self, item: T) -> bool` (waits for room; false once closed), `fn try_push(&self, item: T) -> Result<(), T>` (full or closed gives it back), `fn pop(&self) -> Option<T>` (waits; `None` once closed and empty), `fn close(&self)`, `fn is_empty(&self) -> bool`.
  - `struct Log { lines: Queue<String>, dropped: AtomicU32 }` with `fn line(&self, s: String)` (`try_push`, counting a drop on failure).
  - `struct Shared { config: Config, conns: Queue<(TcpStream, SocketAddrV4)>, log: Log, count: Option<u32>, claimed: AtomicU32, running: AtomicU32 }`, in an `Arc`.
  - `fn claim(&self) -> bool` on `Shared`: true while `claimed.fetch_add(1) < count` (always true without `-n`).

- [ ] **Step 1: Write the failing boot tests:**
  - `test_httpd_serves_while_another_client_is_silent`: httpd with `workers=2` (run by hand with the key in the environment, `workers=2 httpd ...`, if the shell passes `NAME=value` prefixes; otherwise from a service file under svcd as `test_httpd_vhosts_by_host` does), one `sleep 5s | nc 10.0.0.2 8080 &` that sends nothing, then `nc < req1 > rep1` served `200` with the index; `-n 1`.
  - `test_httpd_count_over_two_connections`: `-n 3`, two clients sending at once (`nc < req1 > rep1 & nc < req2 > rep2; nc < req3 > rep3; wait`), three `200` replies, exactly three request lines in the log, exit 0.
  - `test_httpd_refuses_bad_workers`: `workers=25` refused at start, exit 1, message names `workers` (add to the parametrized `test_httpd_refuses_a_bad_config` cases).
  Run; expected FAIL (the first hangs until the step budget: mark the boot with a step budget that fails fast rather than waiting on the default).

- [ ] **Step 2: Implement.** main: config, roots check, bind, URL, then spawn the logger and `workers` workers (each with its `CHUNK` buffer as a `Vec<u8>` allocated once, since a thread's stack is a fixed 16,384 trytes), then loop: `accept`, set read and write timeouts to `timeout` seconds, `push`; if `push` returns false (closed), drop the connection and stop accepting (park in a loop of `accept`-and-drop until the exit ends the process). Worker: `pop` until `None`; per connection read the head and answer as batch 1 does, but `claim()` once a head has arrived and before answering; a failed claim closes unanswered and unlogged. The worker whose claim was number `count` closes `conns` after its reply. Each worker decrements `running` when `pop` gives `None`; the one that takes it to 0 closes the log queue, joins the logger and calls `process::exit(0)`. Logger: `pop` lines (taking every queued line per wake, as one `write` where it can), writing `httpd: N log lines dropped` first when `dropped.swap(0) > 0`. All request lines and the 500 path's line go through `Log::line`; start-up messages stay direct.

- [ ] **Step 3: Run** `uv run pytest tests/test_httpd.py -q`. Expected: all PASS, old and new.

- [ ] **Step 4: Commit** `httpd: a pool of workers fed by an acceptor, and a logger thread`.

---

### Task 6: httpd: HTTP/1.1, persistent connections, head deadlines, giving way

**Files:**
- Modify: `sbin/httpd.rs`
- Modify: `usr/share/svc/httpd` (commented `workers=8`, `timeout=10`, `keepalive=5`)
- Test: `tests/test_httpd.py`

**Interfaces:**
- Consumes: `Queue`, `Shared`, `Log`, `claim` (Task 5); `Request::{version, close, content_length, keep_alive}`, `Refusal` (Task 4); stream timeouts (Task 3).

- [ ] **Step 1: Write the failing boot tests** (requests here are `HTTP/1.1` with `Host: x` unless said):
  - `test_httpd_pipelined_requests_in_order`: one file holding two GETs (`/` then `/README`) and a third with `Connection: close`, sent by one `nc`: the reply file holds three `HTTP/1.1 200` replies in order with the right bodies, only the third carrying `Connection: close`; three log lines.
  - `test_httpd_closes_for_http10_and_close`: an `HTTP/1.0` request with `Connection: keep-alive` and a second request after it in the same file: one reply only, with `Connection: close`.
  - `test_httpd_needs_host_on_11`: no Host: `400`, `Connection: close`.
  - `test_httpd_refuses_transfer_encoding`: `Transfer-Encoding: chunked`: `501`, close.
  - `test_httpd_skips_a_small_body`: a GET with `Content-Length: 5` and `hello`, then a second GET with `Connection: close`: two `200` replies.
  - `test_httpd_cuts_off_a_partial_head`: `{ echo 'GET / HTTP/1.1'; sleep 30s; } | nc ...` with `timeout=2`: the connection closes with no reply, the log has a 408 line with `-` bytes.
  - `test_httpd_idle_connection_gives_way`: `workers=1`, `keepalive=60`: client A sends one request without `Connection: close` and then stays open (`{ cat req1; sleep 60s; } | nc ... > repA &`); client B (`nc < req2 > rep2`) is answered within the run's budget, well before A's 60 s; A got its one reply.
  - `test_httpd_survives_a_client_that_leaves`: a client that sends a request for the big file and closes at once (`head -c` of the reply or `nc` killed), then a normal request is answered `200`.
  - A pass over the existing tests: replies now start `HTTP/1.1`; their requests are `HTTP/1.0` and still close.
  Run; expected FAIL.

- [ ] **Step 2: Implement** the connection loop of the spec, "httpd: a connection", in a worker: a head buffer that keeps bytes past the previous head; the head deadline as an `Instant`, setting the read timeout to the time left before each read; `keepalive` for the first byte of a later head, read in slices of at most one second, checking `conns.is_empty()` between slices and closing to take a waiting connection; the close rules of the Global Constraints; discarding a valid body up to 65,536 bytes after the reply; `Connection: close` exactly on replies followed by a close; `HTTP/1.1` status lines. A write error ends the connection, logged with what was sent.

- [ ] **Step 3: Run** `uv run pytest tests/test_httpd.py -q`. Expected: all PASS.

- [ ] **Step 4: Commit** `httpd: HTTP/1.1 with persistent connections, head deadlines, idle connections give way`.

---

### Task 7: Docs and measurements

**Files:**
- Modify: `sbin/httpd.rs` (module comment), `docs/kernel.md` (Services: httpd), `README.md` (only if it states httpd's limits), `CONTEXT.md`, `AGENTS.md` (only if it names httpd's protocol)

- [ ] **Step 1: Measure** httpd's size in trytes and pages before (main at the branch point) and after; httpd's heap with 8 and with 24 workers (stacks, CHUNK buffers, head buffers, queues); ipd's size before and after, and its heap with 32 connections open (256 ring pages, computed and checked against a run with as many as the test machine allows). Check that an idle machine with httpd and ipd waiting sets no alarm for connections without a limit.

- [ ] **Step 2: Write** httpd's module comment (threads, keys, HTTP/1.1, timeouts, the dropped-lines line), docs/kernel.md Services: httpd, CONTEXT.md entries for the measurements and the decisions (32 connections, `IO_TIMEOUT`, drop-and-count logging), with dates. Say that the dropped-lines path has no test (it needs a console slower than httpd, and the queue lives in httpd, out of reach of host tests).

- [ ] **Step 3: Full gate.** `uv run pytest -q`, `uv run ruff check tests tools`, `uv run ruff format --check tests tools`, `cargo test` in `lib/rust/trystd` and `lib/rust/tryhttp`. Expected: all PASS.

- [ ] **Step 4: Commit** `docs: httpd batch 2, sizes and decisions`.
