# 2026-12-23 · `fence.i` on a slot's new epoch (#278)

A hart that ran a program's page may still hold its instructions when
another program is copied into that page, so it must `fence.i` before
it runs the new one (detrytus isa.md 5.5, 7.12). Nothing showed the
missing fence: detrytus's rounds mode showed every store to code at
once, and parallel mode nearly always did, as a best effort.

- **Where: `resume`'s epoch branch, beside `fence.vm`.** Every copy of
  a program goes into a slot `claim` has just given a new epoch, so the
  hart that first sees the epoch is the one that may hold stale code.
  The alternative, a `fence.i` on every dispatch, measured about 6x
  slower on httpd under `--threads` (detrytus#203's measurements, on
  #278); this one measured free.
- **The test needs detrytus `--strict-fence-i`** (detrytus#227, pin
  4b53dc1), under which a hart keeps what it decoded until its own
  `fence.i`. `run_image` takes `options` for it. Without the fence the
  test fails at 1 hart and at 3 (program 2 runs program 1's code).
- **`words()` reruns in the debugger without the option.** It reads
  only which page each slot took, which the option does not change.
- **Measured, `make benchmark`, rounds mode, laptop, detrytus 4b53dc1:**
  145,047,183 steps without the fence, 145,047,202 with it (19 more:
  one `fence.i` per new epoch a hart sees). Host instructions, medians
  of five: 602.2M without, 600.3M with, inside the runs' spread.
