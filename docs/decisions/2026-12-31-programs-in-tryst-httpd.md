# 2026-12-31 · Programs in Tryst: `httpd`

`sbin/httpd` is Tryst, with its pool of workers and its logger. Of the
programs of `/sbin` only `sshd` is still Rust.

**`crates/tryhttp` is gone.** Its parts are modules beside the server
(`request`, `path`, `config`, `date`, `mime`, `cache`), and its host tests are
those of `sbin/httpd/tests.tst`, which `make tryst-test` runs. Its ring is not
ported: the log's lines wait as one text, which the logger swaps for an empty
one and writes whole.

**`sync` has a `Mutex`,** which keeps what it guards and gives it to a closure
(`with`), or waits on a `Condvar` until the closure has an answer (`wait`).
There are three in httpd: the cache, the connections and the log. `Condvar`
has `notify_all`, which wakes the idle workers at the end.

**A body that several workers send** counts its holders itself (`body.tst`):
Tryst has no `Arc`.

**The logger ends the process.** The Rust joined it from the last worker. Here
the last worker closes the log, and the logger exits once it has written it.

**A thread's stack is 2,187 words.** Filled with a mark and read back over the
runs of `tests/test_httpd.py`, a worker used 702 at most and the logger 50.

**`trystd::net`** takes a limit in `listen`, gives the client's address with
`accept`, and sets a connection's read and write limits in one call. `nc` is
288 trytes larger for it, and still the same pages.

**Differences from the Rust:** a log line that finds no memory is dropped and
counted, as one that finds the queue full. A request
whose `Host` is only a port or a dot gets the default site, where the Rust
could match a vhost of such a name. A stray carriage return in an
`If-Modified-Since` does not part its words. `tests/test_httpd.py` has three
tests more, and is else as it was.

**Measured** (one connection, requests pipelined; the user ticks of httpd's
ten threads in `ps`; the pages are the fewest past `P_PROG0` with which it
served a 408,000-byte file, to `nc` and `wc` on the same machine):

| | Rust | Tryst |
| --- | ---: | ---: |
| Trytes | 61,605 | 43,800 |
| Pages past its own | 3 | 2 |
| Its start | 44,936 | 62,041 |
| 50 of a small page, kept | 1,460,841 | 1,476,588 |
| The same, `recheck=60` | 1,392,705 | 1,445,628 |
| 50 not found | 1,292,195 | 1,341,968 |
| 50 times 304 | 1,667,010 | 1,524,420 |
| 6 of a 58 KB page, kept | 235,762 | 253,192 |
| The same, `cache=0` | 240,125 | 254,526 |
| A file of 387 KB | 89,574 | 104,585 |
| Machine, `workers=1` | 158 | 155 |
| Machine, 8 workers | 172 | 166 |
| Machine, 24 workers | 205 | 191 |
