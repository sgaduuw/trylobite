# 2026-12-13 · httpd logs X-Forwarded-For (#274)

Behind a reverse proxy, or the emulator's NAT, every request's FROM is
the proxy's or the gateway's, so the access log could not tell visitors
apart. Proxies pass the client on in `X-Forwarded-For`, which NAT leaves
alone; httpd dropped it.

- **`fwd=FWD` after `host=HOST`,** the line's last field, so the
  Combined Log Format prefix, and a parser that stops at `host=`, are
  unchanged. `-` without the header; escaped as `host=` is (printable
  ASCII as itself, `"`, `\` and anything else as `\xHH`, spaces as
  `\x20`, since it is not quoted), so `fwd=(\S+)` reads it whole.
- **Recorded, not trusted.** FROM stays the socket's address. Any client
  can send the header, and only the operator knows which proxy is
  honest, so httpd logs the value whole, multi-hop lists included, and
  leaves which hops to believe to the reader. No trusted-proxy setting
  until someone needs one.
- **Every `X-Forwarded-For` line, joined with `, `,** unlike `Referer`
  and `User-Agent`, where the first one is kept: HTTP reads several lines
  of a list header as one list, and a proxy may add a line of its own
  rather than append, so keeping the first would drop hops.
  `Request::forwarded_for` is a `Vec` of the lines, in order.
- **Not `Forwarded` (RFC 7239).** Add it the same way if a proxy that
  sends only that one turns up.
