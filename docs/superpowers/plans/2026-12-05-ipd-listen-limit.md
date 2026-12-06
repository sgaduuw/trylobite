# ipd listen limits as reservations: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every TCP listener in ipd has a limit on its port's connections, held back for it as a reservation, so a burst at one port cannot take entries the others need.

**Architecture:** `IP_LISTEN` takes a second word, the limit, kept in a table beside `ports[NP]` in `user/rust/ipd/src/tcp.rs`. Admission is computed from the 32 entries on each SYN and connect (no running counts). trystd gains `TcpListener::bind_with_limit`; httpd uses it with `min(2*workers+1, 20)`.

**Tech Stack:** Rust (no_std, ipd and trystd), trylobite assembly (`include/layout.s`), Python tests (pytest, `tests/kernel.py`).

**Spec:** `docs/superpowers/specs/2026-12-05-ipd-listen-limit-design.md`

## Global Constraints

- trylobite `AGENTS.md` is binding; tests run from inside the machine.
- `LISTEN_DEFAULT` = 4, `UNRESERVED` = 4, both new `.equ` in `include/layout.s`; reservable total `NTCP - UNRESERVED` = 28 (`NTCP` = 32).
- `listen(port, limit)`: limit 0 = `LISTEN_DEFAULT`; limit < 0 = `E_INVAL`; `port` 0 stops and ignores `limit`; over-commit = `E_NOSPC`, nothing changes.
- Re-listen is checked as if the caller's old reservation were gone; stop and process end release it at once.
- Past its limit a SYN is dropped, never answered with a reset.
- Outgoing connections and echo SYNs are taken only when free entries > reserved total; a refused connect is `E_NOSPC`, a refused echo SYN is dropped.
- httpd's limit is `min(2 * workers + 1, 20)`; a refused listen is fatal, exit 1.
- No em-dashes in docs or comments. Commit trailer: `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- The translator cannot lower `llvm.umul.with.overflow.i64`: no u64 `checked_mul` / `str::parse::<u64>` in new Rust.

## Rulings made while planning

- **Outgoing marker.** The spec excludes entries "made by `IP_CONNECT` (`cpid` set)", but `step` clears `cpid` once the connection opens (`tcp.rs`, `if let Some(p) = t.cpid`). Ruling: add `out: bool` to `Tcb` (false in `Tcb::FREE`), set in `connect`, and exclude `out` entries from a listener's count. Same intent as the spec; costs one field if wrong.
- **test_ip.py.** Pass 0 explicitly at every `ip_call("IP_LISTEN", X)` site (`X, 0`), not padding inside `ip_call`: explicit beats a hidden special case.
- **Who holds a reservation.** `ports` and `limits` are indexed by the caller's thread number (`index(m.from)`), as `ports` is today. Tests may listen from several threads of one process.

## Review Focus

1. A connection closing slowly (FIN exchange, descriptor still open) must still count against its port: closing and reconnecting fast must not let a port exceed its limit. Test in Task 2 (`limit_holds_while_closing`).
2. An outgoing connection from a process that later listens on that same ephemeral-range port must not count against the listener. Covered by the `out` flag; test in Task 2 (`outgoing_not_counted`).
3. A thread ending while it listens (no `IP_LISTEN 0`) must release its reservation. Test in Task 2 (`end_releases`).
4. Existing programs that hold more than 4 connections on one `bind` (tcpmany holds 6) now stall; every such caller must pick a limit. Task 1 audits and fixes them; the full suite is the check.
5. httpd keepalive and idle slices must not be disturbed at the default limit 17: the whole existing `tests/test_httpd.py` passes unchanged in Task 3.

---

### Task 1: `IP_LISTEN` takes a limit; trystd `bind_with_limit`

**Files:**
- Modify: `include/layout.s` (IP_LISTEN comment near line 1167; new `LISTEN_DEFAULT`, `UNRESERVED`)
- Modify: `user/rust/ipd/src/lib.rs:270` (pass `m.a[1]`)
- Modify: `user/rust/ipd/src/tcp.rs` (`Tcp` gets `limits`, `listen`, `ended`, `Tcb.out`, `connect`)
- Modify: `user/rust/ipd/src/lib.rs` `server()` (allocate the limits table beside `ports`)
- Modify: `lib/rust/trystd/src/net.rs` (`bind_with_limit`)
- Modify: `tests/test_ip.py` (every one-word `IP_LISTEN` passes 0; new test)
- Modify: `tests/tcpmany.rs` (limit 6), and any other test program found holding more than 4 connections on one listener
- Test: `tests/test_ip.py`

**Interfaces:**
- Produces (ipd, `tcp.rs`): `pub fn listen(srv: &mut Server, pid: i64, port: i64, limit: i64) -> i64`; `Tcb.out: bool`; `limits: &'static mut [u32; NP]` in `Tcp`.
- Produces (trystd): `pub fn bind_with_limit<A: ToSocketAddrs>(addr: A, limit: u32) -> io::Result<TcpListener>`; `bind(addr)` is `bind_with_limit(addr, 0)`. `E_NOSPC` surfaces as `io::ErrorKind::StorageFull` (existing mapping).
- Produces (layout): `LISTEN_DEFAULT`, `UNRESERVED` visible to ipd via `crate::layout` and to trystd via `sys`.

- [ ] **Step 1: Write the failing test** in `tests/test_ip.py`, beside `test_tcp_calls_refuse_what_cannot_be_done`:

```python
def test_listen_limits():
    result = run(
        report(
            ip_call("IP_LISTEN", 9000, -1),   # negative limit
            ip_call("IP_LISTEN", 0, -1),      # a stop ignores the limit
            ip_call("IP_LISTEN", 9000, 29),   # more than NTCP - UNRESERVED
            ip_call("IP_LISTEN", 9000, 28),   # all of it
            ip_call("IP_LISTEN", 9001, 28),   # replaces its own: fits
            ip_call("IP_LISTEN", 9001, 0),    # the default
            ip_call("IP_LISTEN", 0, 0),
        )
    )
    assert said(result) == [L["E_INVAL"], 0, L["E_NOSPC"], 0, 0, 0, 0], result.console
```

Also change every existing `ip_call("IP_LISTEN", X)` in the file to `ip_call("IP_LISTEN", X, 0)` (the two refusals at 65536 and -1 included).

- [ ] **Step 2: Run it to verify it fails**

Run: `pytest tests/test_ip.py::test_listen_limits -v`
Expected: FAIL (`E_INVAL` for -1 comes back 0; `E_NOSPC` comes back 0).

- [ ] **Step 3: Implement.**
  - layout.s: `LISTEN_DEFAULT` = 4, `UNRESERVED` = 4; rewrite `IP_LISTEN`'s comment: `listen(port, limit)`, limit 0 the default, the reservation, `E_NOSPC`, `E_INVAL` for a negative limit.
  - ipd: `limits: &'static mut [u32; NP]` in `Tcp` beside `ports` (allocated in `server()` like `ports`). `listen` checks `limit < 0` (only when `port != 0`), resolves 0 to `LISTEN_DEFAULT`, then `E_BUSY` as now, then over-commit: the sum of other listeners' limits plus this one above `NTCP - UNRESERVED` is `E_NOSPC`, leaving `ports[me]`/`limits[me]` untouched. A stop sets both to 0. `ended` zeroes `limits[me]` with `ports[me]`.
  - `Tcb.out` set in `connect`.
  - trystd: `bind_with_limit` sends `[port, limit as i32]`; `bind` calls it with 0. Doc comment names the reservation and `StorageFull`.
  - `tests/tcpmany.rs`: `bind_with_limit((ADDR, PORT), N as u32)`. Grep `tests/*.rs`, `bin/`, `sbin/` for `TcpListener::bind` and fix any that hold more than 4 connections on one listener at once.

- [ ] **Step 4: Run the tests**

Run: `pytest tests/test_ip.py tests/test_tcp_threads.py tests/test_tcp_timeout.py tests/test_trystd.py -q` and `cargo test` in `user/rust/ipd` and `lib/rust/trystd` if they have host tests.
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add include/layout.s user/rust/ipd lib/rust/trystd/src/net.rs tests/test_ip.py tests/tcpmany.rs
git commit -m "ipd: IP_LISTEN takes a limit, reserved up to NTCP - UNRESERVED"
```

---

### Task 2: Counting and admission

**Files:**
- Modify: `user/rust/ipd/src/tcp.rs` (`input` SYN path, `connect`, counting helpers; module doc)
- Create: `tests/tcplimit.rs`
- Create: `tests/test_tcp_limit.py`

**Interfaces:**
- Consumes: Task 1's `limits`, `Tcb.out`, `bind_with_limit`.
- Produces (ipd, private): `fn count(srv: &Server, port: u32) -> usize` (non-Free entries with `lport == port`, `!echo`, `!out`); `fn reserved(srv: &Server) -> usize` (sum over listeners of `limit.saturating_sub(count)`); `fn free(srv: &Server) -> usize`.
- Produces (test program): `tcplimit CASE`, one case per run, printing `ok CASE` on success and a reason on failure, exit 0 only on success.

- [ ] **Step 1: Write the failing tests.** `tests/tcplimit.rs` takes a case name; each case uses loopback (`10.0.0.2`) as tcpmany does, threads via `trystd::thread`, and waits with `thread::sleep_ticks` (no wall clock). Cases:
  - `limit`: listener limit 2; two connects, one accepted, one not. A third connect in a spawned thread sets an `AtomicU32` when it returns. After `sleep_ticks(W)` the flag is still 0. Drop one pair (client and server side); join the thread; it returned `Ok`. Prints `ok limit`.
  - `default`: `bind` (no limit); four connects succeed; a fifth in a thread has not returned after `W`; prints `ok default`.
  - `reserve`: a spawned thread binds port A with limit 20 and parks; main binds port B with limit 8. Four connects to B succeed (B count 4, reserved 20 + 4 = 24, free 24). A fifth connect, to A or B, is `Err` with kind `StorageFull`. Drop one pair, retry the connect to A until it is `Ok` (bounded retries with `sleep_ticks`); accept it in A's thread. Prints `ok reserve`.
  - `overcommit`: thread holds A with limit 20; main binds B with limit 4, then `bind_with_limit(C, 9)` is `StorageFull`; main still accepts a connect to B. Prints `ok overcommit`.
  - `release`: thread binds A with limit 24 then drops it and signals; main's `bind_with_limit(B, 9)` fails before the signal and succeeds after. A second thread binds A with limit 24 and returns from its closure without dropping explicitly before ending (thread end, `ended`); main's `bind_with_limit(B, 9)` then succeeds. Prints `ok release`. (Covers Review Focus 3.)
  - `closing`: listener limit 1; connect, accept, client drops; immediately a second connect in a thread does not return within a short wait while the server side is still open; server drops; the thread's connect then succeeds. Prints `ok closing`. (Review Focus 1.)
  - `outgoing`: main connects out to a listener on port A from an ephemeral port P (read `local_addr`), then a thread binds P with limit 1; a connect to P succeeds (the outgoing entry on P did not count). Prints `ok outgoing`. (Review Focus 2.)

  `tests/test_tcp_limit.py` runs each case with `pytest.mark.parametrize`, `link="loop"`, asserting `exit_code == 0` and `f"ok {case}\n" in result.after_boot`. Size `ram_pages` for the most entries a case opens at once (`reserve`: 10 entries, 8 pages each; follow tcpmany's arithmetic comment) and `max_steps` like `test_tcp_threads.py`.

- [ ] **Step 2: Run to verify they fail**

Run: `pytest tests/test_tcp_limit.py -v`
Expected: `limit`, `default`, `reserve`, `closing` FAIL (extra connections get in); `overcommit`, `release`, `outgoing` may pass on Task 1 alone.

- [ ] **Step 3: Implement admission in `tcp.rs`.**
  - `input`, SYN with no connection: if a listener `who` owns `s.dport`, drop the SYN (plain `return`, no `refuse`) when `count(port) >= limits[who]`. If it is the echo service, drop it unless `free > reserved`.
  - `connect`: before `alloc`, return `Some(E_NOSPC)` unless `free > reserved` (after the descriptor is reserved, as the existing `E_NOSPC` paths do; check that path frees it or matches what they do).
  - Update the module doc and `listen`'s doc comment: limits, reservations, admission.

- [ ] **Step 4: Run the tests**

Run: `pytest tests/test_tcp_limit.py tests/test_ip.py tests/test_tcp_threads.py tests/test_tcp_timeout.py -q`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add user/rust/ipd/src/tcp.rs tests/tcplimit.rs tests/test_tcp_limit.py
git commit -m "ipd: admit by listener limits and hold reservations for idle listeners"
```

---

### Task 3: httpd listens with its limit

**Files:**
- Modify: `sbin/httpd.rs` (near line 231; module doc)
- Modify: `usr/share/svc/httpd` only if its comments mention connections
- Create: `tests/tcpfill.rs`
- Modify: `tests/test_httpd.py`

**Interfaces:**
- Consumes: `TcpListener::bind_with_limit` (Task 1).
- Produces: `tcpfill PORT N TICKS`: opens N connections to PORT from N threads, waits TICKS, prints `in K of N` (connects that returned `Ok`), then binds an unused port with limit 1, connects to it, prints `other ok`, and exits 0 without waiting for the stalled threads.

- [ ] **Step 1: Write the failing test** in `tests/test_httpd.py`:

```python
def test_httpd_limit_follows_workers(shell):
    # workers=1: limit 2*1+1 = 3. Four idle clients: three get in.
    line = f"workers=1 keepalive=60 timeout=60 httpd -p {PORT} 2> log & tcpfill {PORT} 4 {TICKS}\n"
    ...
    assert "in 3 of 4\n" in out, out
    assert "other ok\n" in out, out
```

Fill `...` with the file's existing run pattern (`bin_disk(programs=(ROOT / "tests/tcpfill.rs",))` alongside httpd); pick `TICKS` well inside httpd's timeout as other tests in the file do. Also a refusal test: start a listener holding 28 (a `tcpfill`-free way: `nc -l` is 4, so use a small `tests/tcplimit.rs` case or a new `hold` mode in `tcpfill` that binds a port with a given limit and sleeps) and assert `httpd` exits 1 with `httpd:` and `no space left` on stderr.

- [ ] **Step 2: Run to verify it fails**

Run: `pytest tests/test_httpd.py -k "limit or space" -v`
Expected: FAIL (`in 4 of 4`, or the refusal test exits 0).

- [ ] **Step 3: Implement** in `sbin/httpd.rs`: `let limit = (2 * workers + 1).min(20)`; `TcpListener::bind_with_limit((UNSPECIFIED, port), limit as u32)`. The existing `?` reports the error as trystd words it (`no space left`) and exits 1; confirm the message format matches other startup errors. Module doc: the limit and why 20.

- [ ] **Step 4: Run the tests**

Run: `pytest tests/test_httpd.py -q`
Expected: all pass, the existing ones unchanged (Review Focus 5).

- [ ] **Step 5: Commit**

```bash
git add sbin/httpd.rs tests/tcpfill.rs tests/test_httpd.py
git commit -m "httpd: listen with a limit of 2*workers+1, at most 20"
```

---

### Task 4: Docs, measurements, full gate

**Files:**
- Modify: `docs/kernel.md` (The network, line ~1082: limits, reservations, admission, `E_NOSPC`; Services, line ~1797: httpd's limit, sshd/telnetd 4 each, `nc -l` refused when 28 are reserved)
- Modify: `CONTEXT.md` (new dated entry: reservations chosen over plain caps, a backlog and a blunt reserve; the numbers 4, 4, 28, 17/20; a dated correction to the httpd batch 2 entry's "a burst can take all 32")
- Modify: `docs/superpowers/specs/2026-12-05-ipd-listen-limit-design.md` (one dated note: the `out` flag replaces "`cpid` set")

- [ ] **Step 1: Measure** ipd's binary size on main (87b7e07) and on this branch; record both in the CONTEXT.md entry.
- [ ] **Step 2: Write the docs** above; no em-dashes.
- [ ] **Step 3: Full gate**

Run: `make test` (or the repo's full pytest invocation), `ruff check`, and the Rust host tests.
Expected: everything passes; report the counts.

- [ ] **Step 4: Commit**

```bash
git add docs/kernel.md CONTEXT.md docs/superpowers/specs/2026-12-05-ipd-listen-limit-design.md
git commit -m "docs: ipd listen limits and reservations; measurements"
```
