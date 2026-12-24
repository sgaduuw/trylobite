# 2026-12-14 · httpd reads a file's first piece before its head (#233)

Short of memory, httpd answered `200 OK` with a `Content-Length`, then
closed the connection without a byte of body. The cause, measured at
158 RAM pages past `P_PROG0` with `workers=1`: the file opened, but
fsd's first read needed a page for a block window, and `SYS_WINDOW`
had none (`E_NOMEM`). The head had gone out before that read.

- **The first piece goes before the head.** `answer` reads up to
  `CHUNK` bytes, then sends the head and those bytes, then streams the
  rest as before. A failure on that read is answered with a status that
  says so and logged with the path: `503 Service Unavailable` for out of
  memory (it may pass), `500` for anything else. `status_of` gives it,
  so a lookup or open out of memory is a `503` as well, where it was a
  `500`. The read costs nothing extra: it is the read `send_file` made
  first anyway.
- **A later failure cannot be a status.** The head is out; the
  connection ends short of `Content-Length`, which HTTP clients treat as
  a cut reply, and the connection's loop logs the error, as it did.
  Reading the whole file first would bound it by the heap again, which
  the streaming (2026-12-03) was for.
- **No `Retry-After`.** Nothing knows when memory frees.

**Test.** `test_httpd_answers_503_when_the_first_read_runs_out_of_memory`
ran at `SMALL_RAM_PAGES - 2`. On the old httpd it got the 200 with an
empty body. Since #305 it reads from a device whose reads all fail with
`E_NOMEM` (2026-12-15 entry).
