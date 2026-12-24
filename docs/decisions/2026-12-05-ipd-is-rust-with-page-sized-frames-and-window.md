# 2026-12-05 · ipd is Rust, with page-sized frames and window scaling (#189)

httpd served at 28.7 guest steps a byte, and most of what was left is
paid once a frame: system calls, scheduling, a segment's TCP work.
detrytus now carries frames of up to a page and its `--net user` scales
TCP windows, but using them needed TCP buffers bigger than ipd's block
windows held, window scaling and a new frame layout, in 3,235 lines of
assembly. Eelco chose to port ipd to Rust with those features
(docs/superpowers/specs/2026-12-05-ipd-rust-design.md).

- **Rust for the protocol, assembly for the per-octet loops.** fsd's
  port was several times slower at first, most of it in per-byte work,
  so `ip_sum` and `ip_tcopy` stay hand-written leaves (`user/ip_sum.s`,
  `user/ip_copy.s`) that the crate calls as fsd calls `fs_sum`.
  `user/ipd.s` is now the wrapper, as `user/fsd.s` is: the entry, the
  system call stubs, word-aligned buffers and those leaves. Everything
  else is `user/rust/ipd`, ported behaviour for behaviour, and the IP_
  interface is unchanged. `ip_tshift` went with the assembly server, its
  only caller.
- **Frames up to a page.** `FRAME_MAX` is 19,683 and the MSS 19,629, ours
  and the most we take from theirs (536 if they say nothing).
  `DATAGRAM_MAX` stays 1,472, so UDP's interface and the clients'
  buffers did not change; a longer datagram that arrives is dropped.
- **Window scaling (RFC 7323), ours 2.** Only when both SYNs carry the
  option, and never on a SYN's own window. `Tcb::head` is the one place
  a window field is made and `Tcb::peer_window` the one place one is
  read. A scaled window rounds the room down, so it may offer up to 3
  octets less than the room and its right edge may move back as much
  (RFC 7323 2.4 allows it).
- **Rings of four pages on the heap.** Each way a connection holds
  `TBUF`, 78,732 octets, four full segments. Linear buffers made the
  port slower than the assembly (nc reads 1,460 at a time and each read
  shifted what was left): rings remove every shift (the largest httpd
  download in the tests fell from 114.25 to 97.89 million steps). An
  entry's pair is taken the first time it is used and kept, and entries
  are taken lowest first, so the heap stops at the most connections
  open at once and the free entries are the free list. When the heap
  cannot grow, connect is `E_NOSPC` and a listener's SYN is dropped.
- **RAM.** The server holds 19 pages once serving (the assembly one 11)
  and 8 more for each connection open at once past the first. `run()`
  gives a build with the IP server room for all eight connections
  (`ipd_pages`), and the tight httpd test now starts from 158 pages past
  `P_PROG0` (141 with the assembly server, plus 17).

Measured as for #191 with a profiling detrytus of the page-frame
branch (1,476,822 bytes to the host's curl over `--net user --forward
--live`): steps a byte served 28.7 to 21.3. The assembly server under
the same detrytus still costs 28.7, so the gain is the port's page-sized
segments and scaled windows, not the frames alone. ipd's own code fell
from 6.8 to 4.7 a byte (`ip_sum` 1.05, `ip_tcopy` 0.83, `Frame::put_n`
0.69), and the kernel's work for netd from 7.6 to 4.3, as fewer frames
pass. What is left at the top: the kernel's `memcpy` (3.0 a byte),
`fs_sum` (1.7) and the kernel's `resume` (1.3). httpd writes 2,187
octets at a time (`CHUNK`), which keeps segments far below a page:
with 19,629 a write, an experiment not in this change, a byte cost
11.2. Fourth and fifth downloads 2,630 and 2,001 KB/s, and 1,533 and
1,661 on a second boot, on a busy host. `IP_PAGES` is 2, the deepest
call chain 1,842 of the 29,523 trytes of stack it maps at boot.

**Tests.** The existing IP, httpd, ssh, telnet, dhcp, net and wide-time
suites are the contract and pass as they were, but for `TBUF` and two
TCP tests, which now write from a heap's end (two rings do not fit a
one-page image) and allow a scaled window's 3 octets. New:
page-sized segments with a scaled window, a peer without scaling and
one with a 1,460 MSS (through `tests/tcp_peer.py`, a Python TCP peer
over `--net udp`), a shift above 14 clamped, a zero window probed and
reopened, buffers reused across twenty connections, a datagram past
`DATAGRAM_MAX` dropped, a page-sized frame through netd, 100,000
octets through the echo service, and a transfer of a whole ring that
crosses the end of a send ring and a receive ring, checked octet for
octet. That last one failed with a ring that never wraps (the octets
ran on over the ones waiting in the next ring) and with a second piece
three octets off its start; the echo test alone passed with the first.
