# 2026-12-23 · A MemStore owns its blocks

The Tryst tests' store (`tryst/tryfs/mem.tst`) was a handle to one of
four fixed static disks of at most 729 blocks, from before Tryst had a
heap. It now holds its blocks as the Rust's does, each in a `Box`, so a
disk is any size and a test holds as many as it has memory for.

- **The stale-store check is gone with what it was for.** No store can
  take another's disk, so the turns, the panic at a stale store's next
  use and `panic_stale_discard.tst` went, and so did every `unsafe` in
  the file. `word`, which skipped the check for speed, has nothing left
  to skip.
- **The reserve's sizing is carried**, the last test that waited for
  this: `reserve_size.tst`, a 7,000-block disk in an image of its own
  (`reserve_image.tst`). Its twelve peaks are the Rust's, figure for
  figure (the ones include/layout.s cites), run 2026-12-23.
- **The memory needs nothing said.** The new image has two disks of
  7,000 pages at once, the one the calls start from and the copy a call
  is tried on; `detrytus run` gives 59,049 pages by default.

**Measured**, `detrytus run --stats`, detrytus 4b53dc1, the same tests
with the same output but for the last row:

| Image | Static disks, steps | Heap, steps |
| --- | ---: | ---: |
| lib.tst | 47,258,856,409 | 40,420,108,289 |
| sweeps_image.tst | 74,245,608,806 | 61,890,673,279 |
| model_image.tst | 46,600,548,819 | 43,185,069,415 |
| power_image.tst | 46,896,392,939 | 39,573,466,182 |
| reserve_image.tst | | 26,932,369,702 |

The file server's section and its tests compile to the same bytes: they
use the crate, not this store.
