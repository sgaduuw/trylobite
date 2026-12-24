# 2026-12-17 · httpbench's 150 MiB workload, opt-in (`huge1`, `huge4`)

**Problem.** `big.bin` (1,476,822 bytes) is the historical download, not
a large file: a request's fixed costs weigh heavily at that size, and the
slow configurations (threads at its default device latency, about
0.7 MB/s) got 3 to 4 requests in a window.

**Decision.**
- **A file of exactly 150 MiB** (157,286,400 bytes, Eelco's choice), made
  from the fixed seed (`SEED`, its own `random.Random` stream, so the
  other files' bytes and digest are unchanged) and fetched by `huge1` (1
  client) and `huge4` (4).
- **Opt-in, in every way.** It is not among the default workloads (still
  `small` alone: `DEFAULT_WORKLOADS`), the file is made and put on the
  disk only when a workload names `/huge.bin` (`files_for`), and no test
  makes it, builds the large disk or boots detrytus for it (CI runs the
  suite with `-n auto`). Why: **REASONED** from the costs below: a disk
  of about 330 MB, a disk build of minutes, and a run of minutes (215 s a
  fetch at 0.7 MB/s). The tests pin its digest by streaming 1 MiB chunks
  (`huge_chunks`, 0.6 s, 8 MB of memory), and the rest at stand-in sizes.
- **Counted, not windowed.** A fetch takes minutes, so a window of
  seconds cannot hold one. Each client fetches the file `--fetches` times
  (2 by default; `NAME=PATH:CLIENTS:COUNTx` for a workload of one's own),
  with no warm-up, and the rate is the bytes over the time from the first
  request's start to the last one's end (`Span`). p50 and p99 are per
  request as before. The windowed workloads, their defaults and the gate
  are unchanged. A counted workload's tuple is
  `(name, path, clients, 0.0, count)`; the others stay four long.
- **Patience scaled.** `REQUEST_TIMEOUT` (30 s) stays for the windowed
  workloads. A counted client waits it plus `clients * size / 100 kB/s`
  (`patience`: 1,603 s for one client, 6,321 s for four), on the head and
  the body alike, since four clients may queue behind one another in
  httpd. A reply that needs longer is still a `TimeoutError`, and a run
  with one is still `failed`.
- **The disk.** 150 MiB at a tryte a byte, a page (19,683 trytes) a
  block, is 7,991 blocks. **MEASURED:** 1, 1,000 and 2,000 pages put
  took 1, 1,000 and 2,000 free blocks, so the tree costs none worth
  counting. The file system cannot grow (`tryfs` has `new` and no
  resize), and `make`'s 243 blocks do not hold it, so a disk for it is
  built: `make BLOCKS=8400 DISK=disk-huge.img httpbench
  HTTPBENCH="--workload huge1"` (`disk-huge.img` is ignored by git). The
  default `make disk` is unchanged. Given a disk with no room, httpbench
  stops before it boots anything and says the BLOCKS to build
  (`check_room`: the blocks the disk uses, the files', the reserve of
  the disk to be built and 16 spare). The reserve is tryfs's
  `min(RESERVE_BLOCKS, blocks / RESERVE_SHARE)`: 9 on make's 243 blocks,
  27 from 729 up, so `blocks_to_build` takes the reserve of its own
  answer and repeats until it holds (the first version took the current
  disk's 9 and suggested a disk its own check refused; review).
  Computed from the measured default disk (131 of 243 blocks used) for
  the four files: 8,245 (**REASONED**). `FS_MAX_BLOCKS` is 19,683. The 8,400-block disk passes
  the check with room for 8,242 blocks against 8,087 needed.
- **A counted run is a measurement only if it got every file.** A
  counted row carries `expected` (clients times count); `failed()` rejects
  it on any error or fewer answers than that. A windowed row has the
  fields it had, with no `expected`, and is judged as before (a window's
  errors are data). The first version took
  a run whose second fetch failed as one with a request fewer.
- **`fs.py` gets `write_bytes`** (and `put_www` uses it): `write_trytes`
  takes a list with an int a byte and `struct.pack`s them as arguments,
  which cannot do 157 million. It widens the bytes to 16-bit words with a
  slice assignment and puts the file as before, and makes a program of
  `SETUID` setuid as `write_trytes` does.
- **No httpd change.** **TRACED** in `sbin/httpd/main.rs`: files over
  `cache_file` (256 KiB) are not read whole, and a file goes out in
  pieces ("its size is the disk's to bound, not the heap's", lines 6 to
  8); tryfs bounds a file at `FS_MAX_BLOCKS * PAGE` trytes (3^18 =
  387,420,489, `crates/tryfs/src/inline.rs` `FILE_END`; 369 MiB), past
  150 MiB. **MEASURED** by one run each of `huge1` (below): 2 requests
  of 157,286,400 bytes answered, 314,572,800 bytes in all, 0 errors.

**Measured (a smoke run, not a result).** Detrytus 610e8a8 (release),
`--harts 1`, the disk built with `BLOCKS=8400`, 1 round, 2 fetches, load
average 7.1 at the runs and 8.9 to 11.5 before them (another set of
gates was running on the host, so the figures are rough):

| configuration | MB/s | wall | p50 | p99 | errors |
|---|---|---|---|---|---|
| rounds, JIT | 12.01 | 26.2 s | 11.9 s | 14.3 s | 0 |
| threads, `--device-latency none` | 10.12 | 31.1 s | 12.3 s | 18.8 s | 0 |

Putting the file on the disk (`prepare_disk`, once a matrix) took 82 s at
a load of 11.5, with 641 MB of peak memory; the cold `make` of the
8,400-block disk with the kernel took 4 min 47 s (`-j2`, load 7.6).

**Not done.** The default-latency threads rows (about 215 s a fetch) are
not run. `req/s` in the table rounds to 0.1 for huge: read MB/s. The
first fetch includes the JIT's warm-up (no warm-up phase).

**Test.** `tests/test_httpbench.py`: the default workloads leave huge out
and the file set does too; the size and digest of huge by chunks; chunks
equal one piece; huge is in the file set only when asked for; the parsing
of `huge1`, `huge4`, `--fetches`, `COUNTx` and its bad forms; the span's
arithmetic and the rate from it; a counted load against a stand-in server
(count, connections, bytes, errors, a slow reply that the scaled patience
waits for); the patience's growth; the blocks of a file, the room of a
disk and the BLOCKS to build.
