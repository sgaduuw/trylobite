# 2026-12-05 · httpd logs in the Combined Log Format

Eelco asked for more complete logs: when a request came, what it
referred from and who sent it. The Combined Log Format, so that the
tools that already parse it (goaccess, awstats, a `grep` that knows the
fields) can read httpd's standard error with a small adapter, not a
parser of our own. The line was `httpd: FROM HOST "REQUEST LINE" STATUS
BYTES`; it is now

    httpd: FROM - - [TIME] "REQUEST LINE" STATUS BYTES "REFERER" "USER-AGENT" host=HOST

for example `httpd: 10.0.0.2:49152 - - [15/Jan/2027:08:00:00 +0000] "GET
/ HTTP/1.0" 200 31 "-" "curl/8.7.1" host=example.org`.

- **`host=HOST` is last, outside the format.** CLF has no field for the
  vhost, and httpd's vhosts are the reason the old line had one. Last,
  as a `key=value` after the fields CLF defines, a CLF parser that stops
  at the user agent still gets everything it knows.
- **FROM keeps `address:port`,** not a bare address, as before. The two
  `-` after it are CLF's identd and user fields, which httpd never has.
- **TIME is taken when `serve` starts,** when the connection is accepted,
  before the head is read and not after the reply, so a slow client or
  file does not move it. UTC, `+0000`,
  from `tryhttp::clf_date` (the same `civil_from_days` as `http_date`).
  A clock earlier than `CLOCK_SET` gives a bare `-`, no brackets: the
  rule `write_head` uses to send no `Date`, and no wrong year in a log.
  (Batch 2, 2026-12-05: taken when the request's head has arrived, per
  request, `arrived` in `serve`; a kept connection's later requests each
  have their own.)
- **BYTES is `-` for 0,** CLF's `%b`: a HEAD, a 304 or an empty body.
- **Every free-text field goes through `escape`,** the request line as
  before and now the referer, user agent and host: printable ASCII as
  itself, `"`, `\` and anything else as `\xHH`, so a client cannot end a
  quote or start a line of its own. A field absent, or empty, is `-`,
  the request line too (a client that sent nothing logs `"-"`). A
  request that did not parse (a 400 for its request line, a 431) has no
  referer, user agent or host, so `-`; a 400 for a path that climbs out
  of the root did parse, and logs its real ones.
- **`host=` has its spaces escaped as `\x20`,** the one field outside
  quotes, so that `host=(\S+)` reads it whole.
- **`Request` reads `Referer` and `User-Agent`,** as it does
  `If-Modified-Since`: first occurrence, any case, value trimmed. The
  misspelt `Referrer` is not read.
- The connection errors and path errors on standard error keep their
  lines.

**Tests.** `tests/test_httpd.py`, every expected line changed, and new:
a request with a `"` and a `\` in its referer and a UTF-8 character in
its user agent (escaped), first header wins, empty and absent headers,
400 and 431 lines, a HEAD with `-` bytes, an empty request line (`-`),
spaces in a host, the real headers on a refused path; and the time, with the clock
fixed at 2027-01-15 08:00:00 UTC (the second is the run's, about five
in, so the test fixes the rest) and unset (`-`). tryhttp's unit tests
cover both headers and `clf_date` (the epoch, a second before it, 2000
and 2024 leap days, 2100 which has none, the end of a year).
