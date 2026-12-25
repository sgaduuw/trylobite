# 2026-12-25 · A sender thread in ipd (#234)

The first server to run a second thread. ipd's own work stays on one
thread; a second puts TCP's frames on the wire, so that ipd goes on
serving while the network server sends one.

**Why the send.** netd answers a frame write only when the device has
sent the frame (tryst/netd, "Sending"), and the device sends one frame at
a time. Measured on the Rust ipd (#189, 2026-12-20), ipd spent about half
its cycle off the hart in those writes, and waited for work only 1.5 to
5% of it. Several writes in flight would not speed the device up; what
helps is ipd building the next frame while the device sends this one.
So: one sender, not a pool, and threads elsewhere in ipd are left until a
measurement says ipd's own work is the limit.

**The ring.** TCP builds each segment in a slot of a ring, block windows
3 and 4 (`tryst/ipd/tx.tst`), and goes on; the sender sends the slots in
order and waits for netd as ipd's thread used to. One writer and one
reader each way, so no lock: ipd's thread alone moves `tail`, after the
frame and its length are written; the sender alone moves `head`, after
netd has answered, when the slot may be built in again. Every access to
the record's atomic words is SeqCst, so that a thread which says it
sleeps and then looks again cannot miss the other's move (as Dekker's
flags); a slot's length is a plain word, published by the `tail` store. Two
slots give the overlap; more would let a burst queue, a page each.

**What is shared.** Only the ring's two windows and its `Tx` record. The
`Server` record, the other windows and every connection stay ipd's
thread's alone, which is the invariant every `unsafe` block in ipd was
written under, and still holds. Only TCP's frames go through the ring,
since TCP looks at no send's result (what is lost is sent again); ARP's,
ICMP's and UDP's are still sent from window 0 and waited for, so a ping
still answers with netd's failure. A datagram or a ping may now leave
before TCP frames queued earlier, since netd takes its two callers in
turn. Nothing in ipd depends on that order; one test helper's comment
said a ping came back only after a connection's last segments, which no
longer holds, and was corrected (the next connect's SYN still queues
behind them, so the test it serves is unaffected).

**How each sleeps.** The sender, with nothing queued, sleeps in
`receive`, and ipd's thread wakes it with `notify`. A futex would have
been the obvious choice, and was the first one tried: the kernel powers
off only once every slot left is asleep in `receive` (`rk_down_idle`),
so a sender asleep in a futex kept every machine on after its shell
exited. A notice sent before the sender receives waits for it, so no wake
is lost. ipd's thread, with both slots queued, sleeps in a futex on
`head`: the sender is then always in a send, which netd answers.

**What it costs.** Two block windows, the sender's 729-tryte stack
(`IP_SENDER_STACK`; its deepest chain is 96 trytes, and tools/server.py
checks each thread's entry against its own stack) and the record: the
streaming httpd test ran on P_PROG0 + 150 pages on main; with the ring it
needs 151 (150 fails, measured 2026-12-25), and now gets 154. A first try
with six slots and a two-page stack needed more than that. And one slot of the process table, so every process started after
ipd has a number one higher than before, which many tests pinned.

**Tests.** The ipd, TCP, network and httpd tests pass on 1 and 3 harts,
the streaming test comparing every byte of a 408,000-byte file. Two
httpd tests needed a client to leave before httpd had sent all of a
240,000-byte file; on main httpd already sent 176,661 to 215,919 bytes
before the cut, and with the ring up to all of it, so the buffers, not
ipd, decided it. They now send 720,000 bytes. A listener test that
waited 30,000 rounds for init to connect, and stopped being long enough
on 1 hart, now waits for init's notice. The host's TCP peer took 30 ms of
quiet as the end of a burst and acknowledged early when a loaded host
paused the sender (a flight of 39,664 octets of 72,000, the whole suite
on 10 workers); it now waits 0.5 s while the window has room for another
segment, and the flight check still fails for a window too small.

Mutants, against a baseline of 230 passed (httpd, ip, ipd_wire and
tcp_threads tests, 1 and 3 harts):

| mutant | result |
|---|---|
| `next` hands out a slot when both are queued | 14 failed |
| `put` never notifies the sender | 152 failed |
| the sender never wakes the server's thread on a full ring | 101 failed |
| `len` written after the `tail` store | 230 passed: survives |

The last is unguarded. A stale length would put a wrong-length frame on
the wire, which the other end drops on its checksum and TCP sends again,
so no test sees it; the order is held by the code and its comment alone.
The stack check's two mutants (the thread checked against the first
thread's budget, and the check skipped) each fail
`test_the_sender_thread_must_fit_its_own_stack`.

**Measured** on coruscant (16 cores), 2026-12-25: `tools/httpbench.py`
with seed 340, 7 rounds per config, workloads `small` (small.html, 8
clients, 10 s) and `big4` (big.bin, 1,476,822 bytes, 4 clients, 5 s), configs `--threads --harts N
--device-latency none` for N = 1, 3, 6, and an unchanged detrytus build
as the control for host drift. Main, the branch, then main again,
back to back:

| | main | branch | main again |
|---|---|---|---|
| small t1n, req/s | 273.5 | 279.5 | 266.7 |
| small t3n | 735.3 | 854.8 | 736.9 |
| small t6n | 656.1 | 785.6 | 655.7 |
| big4 t1n, MB/s | 20.12 | 20.22 | 20.09 |
| big4 t3n | 23.95 | 27.51 | 23.99 |
| big4 t6n | 23.01 | 24.16 | 23.00 |
| control small | 274.0 | 279.6 | 275.2 |

With more than one hart the sender gives 16% (small, 3 harts) to 20%
(small, 6 harts) more requests and 15% more bytes (big4, 3 harts); on one
hart there is nothing to overlap and nothing changes. The two main
passes agree within 3%, as do the controls. Six slots instead of two,
measured the same way later, came within the run's noise of two (big4
t3n 27.36 against 27.29 MB/s) where the host held steady, and the control
moved 30% between those passes on `small`, so that comparison says no
more than that six do not help: two stay.

**Next.** Six harts still do worse than three, on main and the branch
alike; why is not measured here (#234). Before more threads in ipd,
measure where its main thread now waits; a per-process call queue in the kernel and
fsd's threads are separate questions and not in this change.
