# 2026-12-15 · httpd's 503 test reads from a device (#305)

**Why.** The 503 test starved the machine of RAM pages, so that fsd had
no page for a block window. That worked only within a page or two, and
program sizes moved it: fsd makes its windows lazily, and how many it
has made by then depends on what it loaded, mostly sh's image. #223's
PR 5 makes sh larger, and then no page count worked: one page fewer
served the file with 200, two fewer and httpd did not start.

**Decision.**
- `IO_MKDEV` takes a size as its fourth word, 0 for none, and fsd's
  `stat` of the device reports it. Below 0 is `E_INVAL`. trystd's
  `device::serve` sends 0, so null, zero and random are unchanged.
- `tests/nomemd.s` is a test device on raw calls. It registers a size
  past what httpd's cache keeps whole, and answers every read
  `E_NOMEM`. The test serves it with `wwwroot=/dev`, so httpd's real
  503 path runs at any program size.
- fsd's own window `E_NOMEM` is likely unreachable at boot after PR 5.
  A tryfs host test holds it instead: a test store whose load of one
  block fails, and the read must say `E_NOMEM`, not `E_IO`.

**Measured** on main fd20553: `tools/benchmark.py` 153,255,464 steps,
153,255,524 with this change (+60).
