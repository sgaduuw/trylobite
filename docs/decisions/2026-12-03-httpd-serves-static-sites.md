# 2026-12-03 · httpd serves static sites

Design: docs/superpowers/specs/2026-12-03-httpd-design.md. `sbin/httpd.rs`
was a demo for `fetch` to fetch from; it is now a static web server for
a caching proxy to put in front of, with a site per host name
(docs/kernel.md, Services). Its logic that needs no I/O is
`lib/rust/tryhttp`, host-tested with `cargo test` there.

- **One decision per place.** Names, roots and config are `tryhttp`'s;
  `sbin/httpd.rs` does the files and sockets. A refused config is
  httpd's exit 1 before it listens, not a half-working server.
- **Size.** Measured 2026-12-03 with `tools.fs.built(Path("sbin/httpd.rs"))`
  (the program file; the image is six trytes less), one build each: the
  demo on main at b92a52c, 27,778 trytes and 2 image pages; httpd at
  370ca63, 57,202 and 4 (2922890 builds the same file); at e4f7a11,
  after the final review's fixes, 57,282 and 4. By the
  kernel's rule (`spawn_file`, `kernel/rust/trykern/src/mm.rs`: 9,843
  trytes of image in the first page, 19,683 in each after it), a third
  page begins past 29,526, a fourth past 49,209 and a fifth past 68,892.
  Scratch builds, not kept, took parts out to see what each costs: the
  config (`tryhttp::config`, a fixed root instead) about 9,300 trytes, all
  date code (Date, Last-Modified, If-Modified-Since) about 10,900. The
  dates are most likely `i64` day arithmetic, which `detrytus ll` expands
  inline; a reviewer measured an `i32` variant at about 51,706, still 4
  pages, and it was not applied. Back to 3 pages wants about 8,070
  trytes off (57,282 - 49,209). This counts the image, not the stack or
  heap pages a running process adds.
- **Streaming.** A file is read and sent in a 2,187-byte buffer. A
  408,000-byte file was served byte-identical on a machine of 149 RAM
  pages (148 cannot start the session's pipeline: `sh: cannot start it:
  -3`), checked as bigger than the free trytes `free` reported and
  compared byte for byte on the host. The demo on the same machine
  exits 101 (its heap), with an empty reply (d2acd8f,
  `test_httpd_streams_a_file_bigger_than_its_heap`).
- **tryhttp parses date digits by hand.** `detrytus ll` cannot translate
  `llvm.smul.with.overflow.i64`, which `str::parse::<i64>` uses, so
  `parse_http_date` did not link (4d79672; detrytus docs/rust.md lists it
  under "Not yet"). `num()` folds the digits itself, which also stopped
  it taking `+6`.
- **A refused config is done, not failed.** The spec said svcd shows it
  in `svctl ls failed`. svcd counts any exit as `done`, and `failed` is
  for a service it gave up restarting after faults, so it is in `svctl ls
  stopped` and `svctl check httpd` exits 1 (corrected in the spec, dated).
  The reason is only on the console: svctl does not show the last exit.
  Not changed here.
- **Through a file is 404.** `NotADirectory` (`/index.html/x`) answers
  404, not 500. A directory without `index.html` is 403, there is no
  listing, and a request's path is escaped in the log, a 500's too
  (370ca63, found in review).
- **Not yet:** HTTP/1.1, keep-alive, concurrent connections and read
  timeouts. Every reply is HTTP/1.0 with `Connection: close`.
