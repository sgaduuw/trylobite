# 2026-12-14 · httpd keeps the files it serves (#293)

**Why.** Every request httpd served went to fsd: a look-up, an open
and reads, from fsd's one thread, which httpd's workers queue on. Split
out of #234 as the change that needs nothing from detrytus's parallel
mode.

**Decision.**
- **Checked on every request.** httpd still looks the file up, and a
  kept body goes out only under the stamp it was read with: inode,
  length, mtime and ctime. Any write, chmod or chown moves the ctime,
  and a new file at the path has another inode. The times are to the
  nanosecond, so the racy-file guard git needs (a change within the
  clock's tick) is not: and with it, test disks, whose files the host
  stamps after the guest's fixed clock, would never be kept.
- **Kept only when known whole.** A file is read whole, only if the
  heap has room (`try_reserve`; else it streams as before), and kept
  only if a second look-up after the read finds the same stamp. trystd
  has no `fstat`; a change between the two look-ups moves the ctime.
- **Bounded.** `cache` (2048 KiB) in all, `cache_file` (256 KiB) a file,
  least recently used first out. The defaults hold a small site's pages
  and styles; its downloads stream as before. The heap never shrinks,
  so a full cache keeps its pages.
- **Shared.** The bookkeeping is `tryhttp::Cache`, I/O-free and tested
  on the host, behind a `Mutex`; a body is an `Arc<Vec<u8>>` so that a
  worker sends it without the lock and a dropped one lives until sent.
  That `Arc` is one more `alloc-other` in httpd, under ruling 7 (threads
  sharing ownership).

**Measured.** fsd's time per repeated request of a 56 KB page, pipelined
on one connection: 59,497 with `cache=0`, 37,522 with the cache. The
look-up that checks the stamp is most of what is left. Revalidating at
most once a second instead would save it too, at the cost of serving a
changed file for up to a second; not done, the owner's call. On the
detrytus-site disk over a forwarded port (medians of five): 8 pages one
after another 0.189 s to 0.143 s; a 1.5 MB file, over `cache_file`,
0.248 s to 0.220 s. 24 requests for `/` 8 at a time are bimodal on both
builds (rounds near 0.3 to 0.5 s or near 1.07 s, likely a dropped SYN's
retry), so no conclusion from them.

**Test.** `tests/test_httpd.py`: fsd's time per repeated request with the
cache well under `cache=0`'s (red when bodies are read whole but not
kept: 67,220); a hit, a HEAD and a 304 from memory, then an edit of the
same length and a chmod each seen on the next request (red when the
stamp is ignored); a page over `cache_file` streams. `tryhttp`'s unit
tests hold the bookkeeping (red with eviction or the stale drop broken).
