# 2026-12-05 · httpd, second batch: workers, timeouts, HTTP/1.1, sizes

httpd serves more than one client, keeps a connection for the next
request, and gives up on a client that stops. The design is
`docs/superpowers/specs/2026-12-05-httpd-concurrency-design.md`; the
reference is docs/kernel.md (Services: httpd, and `IO_TIMEOUT`).

**Decisions.**

- **ipd holds 32 connections, not 8.** Each takes 8 pages of ipd's heap
  (two rings of four, `TBUF`), so all 32 open take 256; they are taken
  when a connection's entry is first used, so the heap stops at the most
  open at once. The test harness provisions for 8 of the 32
  (`IPD_DEFAULT_CONNECTIONS`, tests/kernel.py), a test that wants more
  passes `connections=`; the many-connections test (tests/tcpmany.rs)
  opens six loopback connections, twelve entries, at once. 32 open was
  computed, not run: it wants 6 + 31 * 8 = 254 heap pages and 3 for the
  image and stack, in pages ipd's process takes from RAM.
- **A generic `IO_TIMEOUT` iocall (-7), not an httpd-only timer.** A
  read and a write time limit belong to the connection (ipd), set by
  `TcpStream::set_read_timeout` and `set_write_timeout`, so every thread
  and descriptor naming it sees the same. ipd has one alarm, set to the
  earliest deadline among held calls with a limit; a call without one
  sets none. Ticks are machine steps and ipd's own work spends them, so
  a limit near a million can pass before ipd sees an acknowledgement on
  its way (docs/kernel.md has the figure).
- **httpd's idle slices treat a timeout as "look again", never a
  failure.** A worker waits on an idle connection a second at a time
  (`IDLE_CHECK`, a one-second read limit) to look for a waiting
  connection, which it gives way to, or httpd ending. A slice that times
  out is the expected end of a wait; on a busy machine it may be short
  (ticks are steps), and a short one only means looking sooner. The
  real limits are `keepalive` (a connection idle after a reply) and
  `timeout` (a request head in all, a write without progress); only a
  head part-sent when `timeout` runs out is a 408.
- **Logging drops and counts; it never waits.** A line for a full queue
  (256 lines) is dropped and counted, and the logger says
  `httpd: N log lines dropped` before the next lines it writes, so no
  worker stalls on a slow standard error and the loss is not silent. The
  count is told with the next line, and by `-n` endings too (`log_lines`
  writes the pending count when `pop` returns None); it goes untold only
  if httpd is killed, or runs on with nothing more to write. **That path
  has no test:** it needs a console slower than httpd, and the queue lives in httpd, out of reach of host tests
  (tryhttp's). Reasoned from the code (`Log::line`, `log_lines`) only.
- **One thread per worker, a pool of 1 to 24, 8 by default.** The keys
  are `workers`, `timeout` (1 to 600 seconds, 10) and `keepalive` (0 to
  600, 5); tryhttp checks them. The most is 24, but that does not leave
  ipd's 32 connections room for others: served (24), queued (the queue
  holds `workers`, 24) and the one main holds can want 49 entries, and
  ipd has no per-listener backlog cap (a SYN takes any free entry), so
  under a burst httpd can hold all 32 at any worker count. A
  per-listener backlog cap in ipd is later work. **Corrected
  2026-12-06:** that no longer holds. Every listener now has a limit in
  ipd and httpd's is `min(2 * workers + 1, 20)`, so a burst cannot take
  more than that; see [ipd: a limit on each listener's
  connections](2026-12-06-ipd-a-limit-on-each-listeners-connections.md).

**Measured 2026-12-05,** the program file by `tools.fs.built` as before
(a build without the cache gives the same).

- **httpd's size.** On main before the batch (a482b5f, and fb1b950 which
  differs only by a plan) 48,698 trytes, 3 image pages; now (a19a758)
  61,879, 4 pages: 13,181 more, and 7,013 under the 68,892 where a fifth
  page begins (by `spawn_file`'s rule: 9,843 in the first page, 19,683
  in each after; a fourth begins past 49,209). The 57,282 of [httpd
  serves static sites](2026-12-03-httpd-serves-static-sites.md) is not
  what main built to by then, the file having shrunk since (not traced);
  a figure of 51,918 reported for the branch point was not reproduced,
  in two builds. Threads, the queues and the HTTP/1.1 rules are the
  13,181.
- **A worker's heap.** A thread's stack is a 16,384-tryte block of the
  heap (`thread::DEFAULT_STACK`), the chunk buffer 19,629 (`CHUNK`) and
  the head buffer 4,096 (`HEAD_MAX`): 40,109 trytes, a little over two
  pages (19,683) with the allocator's units and the thread's own record.
  Eight workers are about 321,000 trytes (16.3 pages), 24 about 962,600
  (48.9). The logger's stack, 16,384, is one more block. The connection
  queue is small (a stream and an address per entry); the log queue is
  not bounded in bytes: a line escapes up to `HEAD_MAX` (4,096) client bytes
  at up to 4 characters each (`\xHH`), about 16.5 KB, so 256 lines are
  about 4.2 MB (about 214 pages), reachable by garbage heads while the
  console is slow. Harmless on the default 59,049 pages; the heap is not
  returned afterwards. Measured with the streaming
  test's machine, a page at a time: the smallest of `P_PROG0` + n RAM
  pages that serves one request was 156 to 159 pages for 1 worker, 171
  to 175 for 8 and 201 to 205 for 24 (a request for a small file; the
  test's 408,000-byte file takes no more heap). That is two pages a
  worker past the first, as computed. The default 8 no longer fit the
  smallest machine (`SMALL_RAM_PAGES`, 160 past `P_PROG0`, which holds
  `workers=1` and the logger), so that test says `workers=1`.
- **ipd's size.** Its image (the `ip` labels, first to `ip_end`) 20,944
  trytes before and 22,168 after, 1,224 more, and 2 pages both times (a
  second page ends at 29,526). `IO_TIMEOUT` and the held calls' limits
  are the growth; 32 connections are a table size, not code.
- **An idle machine stays idle by construction, not by measurement.**
  ipd sets no alarm for a call without a limit (docs/kernel.md, from
  `held.rs`), and a connection starts without limits; httpd's own
  threads set limits only on connections they hold. A listening httpd
  with no client ran 60 million steps on the shell build, before and
  after the batch alike, without output past its URL; but it ran to
  the step limit instead of reporting a deadlock either way (the network
  device may still deliver), so that run cannot tell an alarm from
  none, and it is not a test of it.

**The full gate** (2026-12-05, 2,177 passed, 3 skipped) found one stale
expectation in a test of an earlier batch: `tests/test_trystd.py`'s
`fetch -i` check read `HTTP/1.0 200 OK`; httpd's status line is now
always `HTTP/1.1` (a reply to an `HTTP/1.0` request still says
`Connection: close`). Changed there.

**Final review fixes (2026-12-05).** tryhttp took `Content-Length: 5` with
a following colon-less folded line (` 6`) as 5: a line that starts with
a space or tab is now `SpaceInName` before it is split at a colon. The
corrections above (the 24-worker claim, the log queue's worst case, the
dropped count at `-n` endings) and in docs/kernel.md (the log TIME, the
service file's text, the streaming buffer and floors) came from the same
review. New boot tests: a pause past one second on a kept connection,
`keepalive=0`, and a `Content-Length` over `BODY_MAX`; each was seen to
fail with the rule it covers removed from httpd.
