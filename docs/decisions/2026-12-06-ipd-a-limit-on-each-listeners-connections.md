# 2026-12-06 · ipd: a limit on each listener's connections

ipd's 32 entries were anyone's: a SYN to any listener took a free one, so
a burst at httpd could fill ipd and lock out sshd and telnetd, the way
in to see what is wrong. Each listener now has a limit, and the limits,
not the burst, decide who gets an entry. The design is
`docs/superpowers/specs/2026-12-05-ipd-listen-limit-design.md`; the
reference is docs/kernel.md (The network, Listener limits; Services:
httpd).

**Decisions.**

- **Reservations, not plain caps, not a backlog, not a blunt reserve.** A
  cap per port can add up past 32, so a busy sshd could still crowd out
  telnetd. A backlog (waiting connections only) would not stop httpd,
  which accepts eagerly. A blunt reserve of a few entries for ports that
  hold none needs no new call, but its size is a guess. A limit that is
  also a reservation (ipd keeps the whole limit for the port, used or
  not) is the strongest guarantee; the costs are idle reserved entries
  and that `IP_LISTEN` can now fail, with `E_NOSPC`.
- **The numbers.** `LISTEN_DEFAULT` 4 (what a one-word `listen` gets, so
  sshd and telnetd get four sessions each), `UNRESERVED` 4 (entries no
  reservation may cover, for outgoing connections and the echo service),
  so the limits together are at most 28 of the 32. httpd's is
  `min(2 * workers + 1, 20)`: the served, the queued and the one in
  main's hand, 17 at the default 8 workers, 20 from 10; 20 + 4 + 4 is
  the 28. A listen that would pass 28 is `E_NOSPC` and changes nothing;
  httpd treats it as fatal at start, `httpd: no space left`, exit 1.
- **Past its limit a SYN is dropped, never reset.** The client sends it
  again, as when ipd has no entry free; a reset would end the client's
  try at once. A refused connect is `E_NOSPC`, a refused echo SYN is
  dropped.
- **A count is not a running number.** `count` walks the 32 entries on
  each SYN and connect: entries not free, on the port, neither echo nor
  outgoing, each until its entry is free (a connection that lingers
  closing still counts, or a port could pass its share by closing
  connections). Nothing is kept in step, so nothing can drift; the walk
  costs 32 comparisons per SYN.
- **`Tcb.out` marks an outgoing entry, in place of "`cpid` set".** The
  design spec said an outgoing connection is one with `cpid` set;
  `connect` clears `cpid` once the descriptor is open, so an open
  outgoing connection would then count as a listener's. `out` is set in
  `connect` and stays (dated note in the spec).
- **A SYN to port 0 is now refused.** `ports` holds 0 for a process that
  does not listen, so the old test (`position(|&p| p == dport)`) found
  the first non-listener and parented a SYN to port 0 to it. Admission
  now looks for `p != 0` and the SYN is refused like any to a port nobody
  listens on.
- **`ended` frees a thread's listen too.** A thread's end reaches ipd as
  `NOTE_ENDED` (`thread::bury`, `rk_ipc_ended`) like a process's, and
  `ended` clears the port and limit of that slot, so its reservation is
  free at once. `include/layout.s` and docs/kernel.md said "a process
  ended"; they say "process or thread".
- **trystd.** `TcpListener::bind` still sends one word and gets the
  default; `bind_with_limit(addr, limit)` sends both. `tests/test_ip.py`
  passes 0 explicitly at every `IP_LISTEN` site, so the default never
  depends on a register's leftover.
- **A listener's SYN takes no entry another holds back.** It was taken
  whenever the port was under its limit and an entry was free. Entries
  counted to no listener (a thread's accepted ones once it listens on
  another port, a stopped listener's unaccepted ones, a stopped
  service's closing ones) can leave fewer free than are held back, and
  then one listener ate another's reservation. Now it needs free >
  reserved less its own held-back (final review; tcplimit `orphan`).
- **httpd: an idle connection also gives way when httpd is full.** From
  20 workers on httpd's limit, 20, is no more than its workers: every
  connection it holds is served, the queue stays empty, and ipd drops
  the next SYN before it can reach the queue, so no idle connection gave
  way and a new client waited out a whole keepalive (final review).
  Eelco's decision: an idle kept connection gives way after an
  IDLE_CHECK slice when httpd holds as many connections as its limit
  (`Shared::held`, from main's accept to the close). The case needs
  twenty connections, forty entries on a looped link, so it has no test;
  `test_httpd_counts_closed_connections_out` shows closed connections
  are not counted as held.
- **`NTCP` is in include/layout.s.** It was a literal in tcp.rs while 28
  and 20 were repeated in httpd and the tests. tcp.rs takes it from
  `crate::layout`, httpd's `LISTEN_MAX` is `NTCP - UNRESERVED -
  2 * LISTEN_DEFAULT`, the Python tests use `L`, and `tests/tcplimit.rs`,
  whose counts are worked out for 32/4/4, asserts those at build time.

**Measured 2026-12-06,** ipd's image from `ip_main` to `ip_end` (the
`ip` labels; a build of `tests.kernel.build` with the net and ip
servers, the labels from the image's metadata): 21,630 trytes on main
(87b7e07) and 22,104 on this branch, 474 more, and `IP_PAGES` 2 both
times (a second page ends at 29,526). The limits, the count and the
reserved total are the growth. The 22,168 given for ipd after batch 2
([httpd, second batch: workers, timeouts, HTTP/1.1,
sizes](2026-12-05-httpd-second-batch-workers-timeouts-http-1-1-sizes.md))
was not reproduced from main: the same method gives 21,630 for it, so
what differed between that figure and main's is not traced. A SYN past a
limit costs one walk of the 32 entries.

**Tests.** `tests/tcplimit.rs` runs on a looped link, one case a run
(`tests/test_tcp_limit.py`): a limit of 2 holds one accepted and one
waiting and a third connect waits; `bind` gives 4; with 20 and 8
reserved a fifth connect anywhere is `StorageFull` and a connection to
each listener is still taken; an over-committing listen is `E_NOSPC` and
leaves the caller's earlier listener as it was; a stopped listener, or a
thread that ended without stopping, gives its reservation back at once;
an accepted end that stays open counts after the other end has closed; an
outgoing connection from a port does not count against a listener that
later takes it; a SYN to the echo service is dropped when listeners hold
back all the free entries; a listener under its limit does not take entries
another holds back while a thread's accepted connections, from before it
listened elsewhere, use some. `tests/test_ip.py` has the one-word default, an
`E_INVAL` limit, port 0 stopping with a bad limit, `E_NOSPC` past 28, and the SYN to port 0;
`tests/test_httpd.py` the limit following `workers`, the cap of 20, the
cap being exactly 20 (workers=24 listens beside 8 held, not beside 9), and
a refused listen ending httpd with exit 1.

**The full gate** (2026-12-06, `uv run pytest -n 8`): 2,232 passed, 1
skipped, 2 failed: `tests/test_work_dir.py`'s interrupted-run test
(1 hart, 3 harts) timed out at its 60 seconds while another checkout's
suite ran on the same machine. Run alone, the file passes (6 passed).
`ruff check` and `ruff format --check` clean; `cargo test` in
`lib/rust/trystd` and `lib/rust/tryhttp` pass.
