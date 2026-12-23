# 2026-12-12 · fs_slot_del by binary search, shi for a power of 3 (#265)

Profiling for detrytus#107 found two asm patterns that cost steps no new
instruction was needed for. Eelco chose the long-lived fix for both.

**fs_slot_del** found its slot by walking the sorted array from its first
entry. It now takes the first entry at or after `pos` by lo/hi halving and
checks it is `pos`; the shift of the entries after it is as before, and a
`pos` no slot has still leaves the record `SL_NONE`. `fs_slot_search`
is not reused: it compares a key read out of the leaf, and here the
position is what is compared, so sharing would put a key walk in a loop
that has the answer in its argument. The shape (lo, hi, a middle by
`div`) is the same. `fs_slot_add` and `fs_slot_resize` scan from the end
where the scan is the shift, and stay. Deleting the last of 1,000 slots:
5,020 steps before, 110 after; the middle, 5,519 before, 3,096 after. The
first of 1,000 went from 6,019 to 6,104: it is all shift, which a binary
search cannot save, and the search costs 85 steps that the scan, finding
it at once, did not.

**Every `li rN, 3^k` and `mul` is a `shi`.** 43 sites in the kernel, init,
the servers and `lib/rust-start.s`, hot or not (the issue's "hot asm
only" would have left the next writer a rule with exceptions). `shi rd,
x, k` is `wrap(x * 3^k)` and `mul` gives the low word of the product, so
a product past a word comes out the same:
`tests/test_shi_not_mul.py` runs both on the machine for 18 values (the
largest and smallest word among them) and k = 1 to 9.

- **A constant that is a power of 3 by name** gets an `.assert` beside the
  shift: `PAGE` (3^9, `log_init`, `nt_main`), `NPROC` (3^5, `resume`),
  `PP_SIZE` (3^6, `pp_serve`, `pp_put`), so a change to it cannot leave a
  shift behind.
- **Not powers of 3, left as `mul`:** `3 * FS_SLOT_STRIDE` (1,104), init's
  `ROW` (12), the 4 and 2^32 in `lib/rust-start.s`, 65,536 in `ip_order.s`,
  256 in `ip_tgetn`.
- **Where the `li` was live**, one site: `lib/rust-start.s` loads 3 for a
  `div` and then multiplies by it. The `div` stays on its `li` and the
  `mul` is a `shi`. Everywhere else the register is overwritten before it
  is read again (by the `mul`'s own result, or a `la`/`lw`/`csrr` after it).
- **The guard reads the assembler's listing**, not the source, so a named
  constant is resolved to the number it is, and finds a `li` several
  instructions above its `mul`, which an adjacent-line scan misses (of
  the 43 sites one has an instruction between, the `div` of
  `lib/rust-start.s`, and it also leaves out the products by a constant
  that is not a power of 3). It assembles `shell.s`, `demo.s`,
  `tests/crash.s` and each `lib/*.s` in a copy whose lines carry
  `#file:line` (and `@gen` for the translator's files, which are not ours
  to write and are skipped), so a failure names the line. A new `.s` that
  none of them reaches fails a test of its own. A basic block ends at any
  branch target or jump; programs load at one run address from different
  places, so a target is a pair of section and address.

Measured on one hart, a build per state, seeds 1958 to 1960 with three
clocks (`--ram-pages 6561`; the benchmark is `make benchmark`; httpd is a
300,000-byte file fetched over the loopback link):

| steps | origin/main | del by search | and shi |
|---|---|---|---|
| boot (`exit`) | 932,866 | 932,866 | 928,435 (-0.48%) |
| `make benchmark` | 166,061,447 | 164,633,411 (-0.86%) | 163,425,123 (-1.59%) |
| httpd, 300 KB | 17,102,625 | 16,900,420 (-1.18%) | 16,772,910 (-1.94%) |

The spread across the seeds and clocks was none for boot and the
benchmark (the same count under every seed and clock tried, so no sign
here of the window-order noise of #261), and for httpd at most 15,125
steps (0.09%), under each change.

**What the translator does about it** (measured, not changed; detrytus is
not ours to change here). The Rust the translator emits multiplies by a
constant power of 3 as `li` and `mul` too: 170 of the 1,021 `mul`s in
`kernel/trykern.s` (98), `servers/fsd/fsd-rust.s` (67) and
`servers/ipd/ipd-rust.s` (5), and 100 of 11,439 in the 64 programs of
`bin/` and `sbin/` (477,815 instructions, 0.02% of them). Dynamically,
after this change, the pattern left is the translator's alone: in a
traced boot 4,680 of 927,501 steps (0.50%) are a `mul` by a register
holding a power of 3; in a traced benchmark 482,930 of 163,417,220
(0.30%), 423,719 of them with the `li` within four instructions before
it (0.26%). Before this change it was 9,114 (0.98%) and 1,703,576
(1.03%): those `mul`s fell by 4,434 in boot and 1,220,646 in the
benchmark. Boot saved 4,431 steps, not 4,434: `lib/rust-start.s`'s
`_start` keeps its `li` for the `div`, so its `mul` becomes a `shi` with
no step saved, once per process start (3 in boot). The benchmark's
1,208,288 also comes from runs other than the traced ones. A translator
that emits `shi` for `mul x, 3^k` would save about the 0.26% of the
benchmark that is left (found by a trace through awk, whose dataflow
ignores a constant that came in through memory).
