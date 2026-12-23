# 2026-12-17 · Load measurements for detrytus' parallel mode (#114, stage 5)

**Why.** detrytus' stage 5 has to say whether `--threads` serves more
than rounds does, which needs two things trylobite owns: the benchmark
under `--threads`, and httpd under concurrent load. `make benchmark`
added `--max-steps`, which `--threads` refuses, and looked for rounds'
step count, which a threaded run does not have. The httpd figures in
#114 came from commands that were never kept (#189, #191, #293).

**Decision.**
- `tools/benchmark.py` drops `--max-steps` when `--threads` is among the
  options, ends either mode after `TIMEOUT` (900) wall seconds, and reads
  either `--stats` line: rounds' steps, or the threads line's wall time
  and per-hart `instret`, with a per-hart `compiled` if detrytus gives
  one. The fields are read by name, so one added later is passed over.
  Rounds' output line is unchanged byte for byte (153,276,289 steps at
  60ea6ba). Under threads the count moves with the host's clock and
  scheduling, so only wall time compares; `wc` is the check.
- `tools/httpbench.py` (standard-library Python, `make httpbench`) boots
  a copy of the disk with httpd and dhcp enabled, httpd's shipped config
  plus `recheck=86400` (as detrytus-site runs it), and a file set made
  from a fixed seed (`small.html` 1 KB, `page.html` 56 KB, `big.bin`
  1,476,822 bytes) put by `fs.py`'s www. It runs `detrytus run --live
  --stats --net user --forward PORT:80`, holds stdin, and drives N
  keep-alive clients (asyncio, raw sockets) for a fixed time after a
  warm-up. Closing stdin ends the machine and prints `--stats`. Each run
  reports requests a second, MB a second, p50 and p99 latency, errors,
  detrytus' CPU time (`RUSAGE_CHILDREN`, the whole run: the table's
  `run cpu s`, with `cores` its CPU over its wall time) and the stats
  line.
- **No connection before the guest has settled.** A connection made in
  the first moments of a boot wedged the forward, or the guest's
  listener (not diagnosed), for the rest of the run once in eight boots
  (rounds mode; https://github.com/sgaduuw/trylobite/issues/313). The tool
  waits `--settle` seconds (3), then polls `GET /small.html` for 60 s,
  watching for the process to end. A boot that does not answer is a
  `wedge` line in the output, and a run that comes up and then fails
  (nonzero exit, no `--stats` line, a workload with no answer, a
  timed-out request) is a `failed` line with detrytus' stderr; both are
  run again (`--attempts`, 3), never averaged in. A process that exits
  before it answers is `exited` and is not run again.
- **The warm-up and the measurement are one run on the same
  connections**, the counters starting again at a gate where each client
  has finished its request in flight, so neither a reconnect storm nor a
  request spanning the boundary is in the measurement. A connection idle
  past a second at the gate is replaced, as httpd closes one idle past
  its `keepalive`. Errors are
  counted by kind (`closed, reused`, `closed, fresh`, `short body`,
  `bad head`, status, timeout, each connection-level error tagged reused
  or fresh) with the time since the phase began.
  - `closed, reused` (a kept connection closed before any reply) is
    **MEASURED** to appear only under `--threads`, at the start of the
    measured phase on cold connections: 6, 3 and 3 in three runs of one
    hart with no warm-up, at 0.03 to 0.13 s, and one at about 1.04 s in
    each run. With the 3 s warm-up and the gate there are none in three
    runs. httpd's log, kept for one run, has every request as a 200 and
    no line about them.
  - The cause is **not established**. One candidate is httpd giving up a
    kept connection while its connection queue is not empty (TRACED,
    `sbin/httpd/main.rs`, `keep` at :509 and the give-up at :571; the
    port being full is a separate rule, `full()` at :584). Against it,
    `workers=16` did not remove them (6, 4 and 2 errors with no
    warm-up): the key is in the disk's `/etc/svc.d/httpd`, and
    `tryhttp::config` reads it by name (`config.rs:157`), but httpd logs
    no worker count, so that it ran 16 threads is not shown. The
    recurring error at about 1 s is unexplained.
  - Issue #313 (https://github.com/sgaduuw/trylobite/issues/313, a wedge
    after a connection early in boot) also involves early connections;
    no link is claimed.
- **A matrix is rounds of every configuration once, in random order,
  with a control.** The laptop's speed moves between two levels about 16%
  apart, each steady for minutes (detrytus CONTEXT, PR 4), so a ratio is
  taken inside a round, against the baseline's run of that round, and the
  summary is the median of those ratios with the rounds a configuration
  won. The control is the baseline's options on a second binary built from
  the same commit elsewhere (`--control`); its ratio is 1 unless the speed
  moved between its run and the baseline's. Every run is a JSON line
  (`httpbench.jsonl`, ignored by git), with the host's core mix
  (`hw.perflevelN` on macOS, else the core count).
- Workloads: `small` (small.html, 8 clients, 10 s) is #114's small pages
  served concurrently; `big1` and `big4` fetch `big.bin` with 1 and 4
  clients for 5 s. Each takes `NAME=PATH:CLIENTS:SECONDS` too.
- Results do not live here: detrytus' CONTEXT will have the stage 5 entry that
  answers #114's risks, and pin this tool's commit.

**Not done.** `fsbench.py` still passes `--max-steps` (it counts the
steps of deterministic runs, which mean nothing under `--threads`). The
tool measures `--device-latency` but does not change the 1 ms link poll
of the device thread, which needs a scratch build of detrytus.

**Test.** `tests/test_benchmark.py`: no `--max-steps` with `--threads`
(red before), either stats line with and without the compiled field,
an unknown field passed over, and rounds' report line pinned.
`tests/test_httpbench.py`: the file set's sizes and digest, the argument
lists, percentiles, ratios taken within a round, the host mix, the client
against a stand-in server (keep-alive, a closing server, a 404, a refused
port, a reply cut off after its status line, a short body, a slow answer
whose rate holds wherever the warm-up ends, a client that waited at the
gate on a connection the server closed, the window's length from the
gate), the wedge and its rerun, a run that exits before it answers
(`exited`, not rerun), one that dies or times out under load (`failed`,
not measured), a taken port retried once and not without end, and one
boot of httpd under detrytus, `--net user --forward`, that serves a
second and gets the `--stats` line back. Mutants (timeout rule off, port
retry unbounded, no gate, no idle reconnect, the window from the warm-up)
each turn a test red.
