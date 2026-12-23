# 2026-12-14 · httpd's `recheck` (after #293)

**Why.** With the cache, the look-up that checks a kept file is
unchanged was most of what fsd still did for each request. The
detrytus-site container's files change only when it is built, so on it
every such look-up finds the same file.

**Decision.** A key, `recheck`, the seconds a kept file is sent with no
look-up after the last one (0 to 86,400; 0, the default, looks every
time, as before). The cache keeps, beside each body, an instant until
which it may go out unchecked; httpd passes it in, so `tryhttp::Cache`
still reads no clock. A body is kept with the file's metadata, which is
all a reply from memory needs. A request for a path ending in `/` tries
its directory's `index.html`. Not the default: inside the window an
edit, a chmod (even one that should now refuse the file) or a removal
goes unseen, which is right only where the files change by a rebuild.

**Measured.** fsd's time per repeated request of a 56 KB page, httpd's
log on a pipe: 33,364 with `cache=0`, 12,345 with the cache, 22 with
`recheck=60`. The #293 entry's figures (59,497 and 37,522) included the
log line httpd wrote to a file on fsd, about 25,000 of each.
