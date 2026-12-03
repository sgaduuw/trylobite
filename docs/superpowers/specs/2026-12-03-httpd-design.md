# httpd, first batch: a web server for a real site: design

## Intent

`/sbin/httpd` is a 122-line demo written so `fetch` has something to
fetch in a test (`tests/test_trystd.py`). It is to serve a real site:
pages about detrytus and trylobite, among them a balanced-ternary 101
with illustrations, behind a caching TLS proxy on coruscant. The proxy
takes TLS, HTTP/2 and 3, compression and keep-alive with browsers; httpd
has to serve static files correctly and safely to that proxy, for more
than one site name.

Settled with Eelco, 2026-12-03.

## What exists (main at b92a52c)

- `sbin/httpd.rs`: `httpd [-n COUNT] [-p PORT] [PATH]`. One connection
  at a time, request read up to 4,096 bytes, the request line split at
  spaces. GET only (anything else 400). The target is taken as an
  absolute path on the whole filesystem, unescaped, query and all.
  A directory answers with its entries, a line each. A file is read
  whole into memory, then sent. Every reply is `HTTP/1.0`,
  `Content-Type: text/plain`, `Content-Length`. Each request is logged
  on standard error (`httpd: FROM LINE STATUS`). `PATH` only names the
  URL httpd prints on standard output, which it then closes, for
  `httpd -n 1 notes | fetch -`.
- Measured 2026-12-01: up to 32 MiB served byte-identical at about
  600 KB/s; one byte more panics it (the body's Vec doubles past the
  heap), exit 101.
- `usr/share/svc/httpd`: off, no `svc.cmd`, so svcd runs bare `httpd`
  as `_httpd` (uid 81). It serves whatever `_httpd` may read.
- svcd puts every key of a service file without the `svc.` prefix into
  the service's environment as written (docs/kernel.md, Services).
  `ENV_MAX` is 59,049 trytes. `svctl set` and `get` edit and print
  those keys; a change applies at the service's next start.
- trystd has `SystemTime` (seconds and nanoseconds since the Unix
  epoch), `fs::Metadata::modified()`, `env::var`, threads, and no C
  library. The filesystem has no symbolic links.
- Only trystd has host tests in CI (`cargo test` in
  `lib/rust/trystd`).

## Goals

1. **Document roots.** A request is served from a root directory and
   never from outside it.
2. **Virtual hosts.** The `Host` header picks the root.
3. **URL handling.** The query string and fragment are dropped,
   percent-escapes decoded, `.` and `..` resolved, before the path is
   looked up.
4. **Content types** from the file's extension.
5. **Index files.** A directory is served by its `index.html`.
6. **HEAD**, and the right answer to other methods.
7. **Cache validation.** `Last-Modified` on every file, and
   `304 Not Modified` for a matching `If-Modified-Since`.
8. **Streaming.** A file is sent in pieces, so its size is bounded by
   the disk, not the heap.

## Non-goals (later batches)

- HTTP/1.1 keep-alive, chunked encoding, `Range`, `ETag`.
- More than one connection at a time, and a read timeout. trystd's TCP
  has no read timeout today (only UDP has `set_read_timeout_ticks`); that
  is a trystd and possibly ipd change of its own.
- Directory listings as HTML; reload on SIGHUP; TLS; compression;
  CGI or anything dynamic.
- Keeping httpd alive past an `accept` error: svcd restarts it.
  Corrected 2026-12-03: svcd counts any exit as `done` (a panic's 101
  too) and does not start it again, so httpd stays down after such an
  exit until `svctl start httpd`.

## Anti-goals

- **A request that reaches a file outside its root.** By `..`, an
  encoded `%2e%2e` or `%2f`, a NUL, a backslash or anything else. This
  is the one failure that would make the work worse than the demo.
- **A config that half works.** A mistyped vhost must stop httpd at
  start, not leave one site quietly served from another site's root.
- **A config format of httpd's own.** The service file already is one.
- **A larger memory ceiling instead of streaming.**

## Approaches

1. **Everything in `sbin/httpd.rs`.** Smallest change, one file. The
   path handling, the part most likely to be got wrong, is then tested
   only by booting the machine.
2. **The I/O-free parts in a new crate, `lib/rust/tryhttp`, with host
   tests (chosen).** Path cleaning, percent-decoding, content-type
   lookup, HTTP dates both ways, `Host` matching and parsing the vhost
   keys live in the crate, `no_std`, tested with `cargo test` on the
   host, which can throw a great many hostile paths at them quickly.
   httpd keeps the sockets, files and logging. The pattern trysvc set.
   Cost: one more entry in `tools/fs.py`'s `LIBRARIES` and one more CI
   step.
3. **A config file, `/etc/httpd.conf`.** Most flexible, most code, and a
   second format beside the service file. Rejected.

Eelco chose 2.

## The design

### Configuration: the service file

httpd's settings are keys of its service file, `/etc/svc.d/httpd`,
which svcd hands it as its environment. httpd reads its environment
once, at start.

```
svc.cmd=httpd
wwwroot=/var/www
vhost.site1.name=www.eelcowesemann.nl eelcowesemann.nl
vhost.site1.wwwroot=/srv/eelco
vhost.othersite.name=nu.nl
vhost.othersite.wwwroot=/srv/nu
```

- `wwwroot`: the default root, for a request whose `Host` names no
  vhost or that has no `Host`. If not given, `/var/www`. (Eelco's key
  name.)
- `vhost.LABEL.name`: the vhost's names, split at spaces, as `svc.after`
  and `svc.cmd` split. (Eelco's keys; spaces my call, Eelco floated a
  semicolon too.) `LABEL` only ties a vhost's keys together and appears
  in messages.
- `vhost.LABEL.wwwroot`: that vhost's root.
- httpd refuses to start, saying why on standard error and exiting 1,
  when:
  - a vhost has a name and no wwwroot, or a wwwroot and no name;
  - one name is given by two vhosts;
  - a root (default or vhost) is not an absolute path, does not exist,
    or is not a directory;
  - a `vhost.` key is neither `name` nor `wwwroot`.
  svcd then shows it failed in `svctl ls failed`. (My call: the
  half-working config anti-goal.) Corrected 2026-12-03: svcd counts any
  exit as `done`; `failed` is for faults. A refused config shows in
  `svctl ls stopped`, not `ls failed`, and `svctl check httpd` exits 1.
- Other keys (`PATH`, `HOME`, anything else) are ignored.
- Changing the file takes `svctl restart httpd`. httpd has no reload.
- Run by hand from the shell, httpd has no such keys and serves
  `/var/www`.

### Command line

`httpd [-n COUNT] [-p PORT]`. `-n` and `-p` stay as they are; the port
stays an option, not a key, so the shipped file needs only
`svc.cmd=httpd`, and a test can pass `-p 8080`. The `PATH` operand goes:
httpd prints `http://ADDR:PORT/` on standard output and closes it, as
now. (My call; it only ever named the URL to print.)

### A request

The order:

1. Read the request head, up to the empty line, at most 4,096 bytes as
   now. Over that: `431 Request Header Fields Too Large`.
2. Request line: `METHOD TARGET VERSION`, three words. Otherwise `400`.
3. Method: `GET` and `HEAD` are served. Any other: `405 Method Not
   Allowed` with `Allow: GET, HEAD`.
4. Target: origin form (`/path?query`), or absolute form
   (`http://host[:port]/path?query`), whose host then overrides the
   `Host` header (RFC 9112 3.2.2). Anything else (`*`, authority form,
   a relative path) is `400`.
5. Host: from the absolute-form target, else the `Host` header. The
   port is dropped, a trailing dot dropped, compared ignoring ASCII
   case against every vhost name. No match, or no `Host`: the default
   root. (My call: lenient, since the proxy sends one.)
6. Path, in the crate:
   - drop everything from the first `?` or `#`;
   - split at `/`, percent-decode each segment on its own, so an
     encoded `%2f` is part of a name, not a separator;
   - refuse (`400`) a segment that decodes to contain a NUL, a `/` or a
     `\`, or a malformed escape (`%` not followed by two hex digits);
   - drop empty and `.` segments; `..` removes the segment before it,
     and a `..` with nothing before it is `400`;
   - the result is a list of plain names, joined under the root. It can
     contain nothing that leaves the root, which the host tests pin.
7. Look it up under the root:
   - **A file:** `200`, with its content type, `Content-Length`,
     `Last-Modified`; for GET, the bytes.
   - **A directory, target not ending in `/`:** `301 Moved Permanently`
     with `/` added and the query kept, so the page's relative links
     work. `Location` is built from the cleaned path, each name
     percent-encoded again, never from the raw target: `GET //evil.com`
     must not answer `Location: //evil.com/`, an open redirect to
     another site. The query goes back as it came, with any byte
     outside printable ASCII percent-encoded. (My call; the crate so
     has an encoder too.)
   - **A directory ending in `/`:** its `index.html`, served as a file.
     No `index.html`: `403 Forbidden`. No listings.
   - **Not there:** `404`.
   - **Not readable by `_httpd`** (`E_ACCES` or `E_PERM`): `403`.
   - **Any other error:** `500`, logged.
8. Conditional: a file with an `If-Modified-Since` that parses as an
   HTTP date and is at or after the file's modification time (in whole
   seconds) gets `304 Not Modified`, its `Last-Modified`, no body. A
   date that does not parse is ignored (RFC 9110 13.1.3).

### The reply

- Status line `HTTP/1.0 CODE REASON`, and `Connection: close`. httpd
  still answers one request a connection.
- `Content-Length` on every reply, including `304` and HEAD, where it
  says what GET would send (for 304, it may be left out).
- `Date` when the clock is set: if `SystemTime::now()` is before
  2026-01-01 (ntpd has not set it), no `Date`, as RFC 9110 6.6.1 allows
  a server without a clock. (My call.)
- `Last-Modified` for a file, in IMF-fixdate (`Sun, 06 Nov 1994
  08:49:37 GMT`).
- Error replies carry a short `text/plain; charset=utf-8` body, as now
  (`not found\n`). A `301` carries `Location` with the path, not a full
  URL (RFC 9110 10.2.2 allows that).
- The file's bytes go out in pieces of a fixed buffer, with
  `Content-Length` from its metadata. If the file is shorter by the
  time it is read, the connection is closed early; the proxy sees a
  short body and does not cache it.

### Content types

A table in the crate, by the extension after the last `.` of the last
name, compared ignoring ASCII case. At least:

| Extension | Type |
|---|---|
| html, htm | text/html; charset=utf-8 |
| css | text/css; charset=utf-8 |
| js, mjs | text/javascript; charset=utf-8 |
| json | application/json |
| txt | text/plain; charset=utf-8 |
| xml | application/xml |
| svg | image/svg+xml |
| png | image/png |
| jpg, jpeg | image/jpeg |
| gif | image/gif |
| webp | image/webp |
| avif | image/avif |
| ico | image/x-icon |
| woff2 | font/woff2 |
| woff | font/woff |
| pdf | application/pdf |
| wasm | application/wasm |

No extension or an unknown one: `application/octet-stream`. Not
configurable in this batch. (My call: the files are UTF-8, and the
site's own types are what the table needs.)

### Logging

One line a request on standard error, as now, with the host added:
`httpd: FROM HOST "REQUEST LINE" STATUS BYTES`. Start-up messages and
config refusals in `httpd: what: why` form, per AGENTS.md.

### The crate: `lib/rust/tryhttp`

`no_std`, no system calls, no allocation where a slice will do. Its
surface is the builder's, covering: the path cleaner, percent-decoding,
content type by name, IMF-fixdate formatting and parsing (the two
obsolete forms RFC 9110 5.6.7 says a recipient should accept too),
`Host` normalising, and turning a list of `(key, value)` pairs into the
default root and vhost table, with every refusal above as an error the
caller can say. Host tests for all of it, among them the traversal cases
(`/..`, `/a/../../b`, `%2e%2e`, `%2f`, `%00`, `%5c`, `%`, `%g0`, mixed
case escapes, very long paths), the `301` location of `//x` (`/x/`, not
`//x/`) and dates round-tripping across leap
years. CI runs them as it runs trystd's.

### Disk

- The build creates `/var/www`, root's, mode 755, with a placeholder
  `index.html` (root's, 644), so an enabled httpd serves a page.
- `usr/share/svc/httpd` gains `svc.cmd=httpd` and commented examples of
  `wwwroot` and the vhost keys. It stays off.
- `/srv` is not created; a vhost root is the admin's to make.

## Costs to measure and record

httpd's size in trytes and pages before and after (CONTEXT.md). It
already pays for `core::fmt`. If it takes another page, say so.

## Left to the builder

- The crate's exact API and names, the send buffer's size, how the
  table is laid out.
- How `tools/fs.py` and the Makefile put `/var/www` on the disk.
- Tests from inside, per AGENTS.md: at least a vhost by `Host`, the
  default for an unknown host, an absolute-form target, a refused
  config (svcd shows it failed; corrected 2026-12-03: httpd exits 1,
  svcd lists it in `svctl ls stopped`, and `svctl check httpd` exits 1),
  the content type of an `.html` and a `.png`, `index.html`, the `301`, `403` for a directory without index
  and for an unreadable file, HEAD with no body, `405`, `304` and a
  later-modified file's `200`, a traversal attempt answering `400`, and
  a file bigger than httpd's heap served byte-identical.
- `tests/test_trystd.py`'s httpd test moves to the new command line
  (no `PATH` operand; it serves from a root it makes).
- Docs: where httpd is described (docs/kernel.md Services, README's
  daemons line), CONTEXT.md for the measurements and any new term.
