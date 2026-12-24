# 2026-12-12 · ipd on trynum's Word, B32 and usize (#222, PR 3)

PR 3 of 3 moves the IP server onto trynum, as PR 2 moved fsd. ipd's
eight files are at 0 `int-binary` and 0 `unsafe-no-safety` (from 344 and
15), and the baseline has no ipd entry.

- **The binary/ternary line.** What a frame field holds, or what wraps
  modulo 2^32 or 2^16, is `B32`: addresses, ports, sequence and
  acknowledgement numbers (added and subtracted modulo 2^32 on `B32`),
  the identification, Ethernet halves, checksums. One-octet fields
  (flags, protocol, TTL, ICMP type, option kinds) are `u8`. A length, a
  window, an MSS or an offset once read is a `usize`. What a client or
  the kernel gives is a `Word`, converted once with `B32::from_word` or
  `to_usize`, None being the E_INVAL the old range checks gave. The
  survey's ambiguous cases went by that rule, with three choices: the
  RTO state (`rto`, `srtt`, `rttvar`, `rt_sent`) and every time are
  `Word`, as clock values; the UDP slot numbers and the held count are
  `usize` counters, which wrap after 2^32 as the `u32` did; and the MAC
  halves from NT_ADDRESS take `B32::wrapping_from_word`, the low 32 bits
  as before, rather than a new refusal at startup.
- **The leaves are declared over `usize`, `B32` and `Word`** (`ip_sum`,
  `ip_ngetn`, `ip_nputn`, `ip_tgetn`, `ip_tputn`, `ip_tcopy`, `csrr`,
  `lw`) and are unchanged; rustc gives them the same IR. `csrr`'s CSR
  number is the literal at its two calls.
- **SAFETY that holds on its own.** Every `Frame` access checks the page
  it is in (`get` and `put` at one octet, `get_n`, `put_n`, `tget_n`,
  `tput_n` and `sum` at their length), so no access trusts a caller's
  offset; what comes off the wire is still read only at offsets its
  length was checked to hold, so the checks never change an answer. A
  `Piece` of a frame or of a connection's rings is made only in
  frame.rs, inside its window or ring (`Ring` is made only from room the
  heap gave), so the one copy, `frame::copy` through `ip_tcopy`, is
  sound for any pieces. The windows are made before any frame is
  touched, or ipd has ended.
- **`Frame::copy` moves as through a temporary.** It used
  `copy_nonoverlapping` between two frames that may be one: undefined
  behaviour, though the kernel's memcpy is `tmove`, which copies through
  a temporary, and no caller passes one frame twice, so the machine gave
  the right octets and no test could see it there. It goes through
  `frame::copy` and `ip_tcopy` now (tests/test_ipd_copy.py holds
  `ip_tcopy` over itself). On the host, rustc's debug precondition check
  aborts the old form ("ptr::copy_nonoverlapping requires ... the
  specified memory ranges do not overlap", exit 134).
- **No out-of-line call over trynum, no `ll$` division and no indirect
  call**, held by `tests/test_ipd_calls.py` (seen red on 3948e9d with
  `ll$sdiv64` in `Server::serve` and `ll$srem64` in `take_buffers`).
  The RTO smoothing divides words; the heap's word alignment is a
  `usize` remainder. Range `contains`, `Ord::clamp` and `Time`'s derived
  order were calls at opt-level z and are spelled out;
  `B32::wrapping_from_word` is `#[inline(always)]`. What remains: the
  leaves, trysys's `call`, `more` and `exit`, `abort`, memcpy, memset,
  and ipd's own functions.
- **The wire test** (`tests/test_ipd_wire.py`, `tests/ipd_wire.txt`)
  holds every frame ipd sends to `tests/tcp_peer.py`'s peer in one
  script: ARP both ways, the program's own UDP send ("listening", which
  waits on the ARP), an ICMP echo, the UDP echo service, a connection
  the peer makes to the program's listener (it receives "hello", five
  octets, and sends "world!", six, then both close), the program's
  IP_PING of the peer, an IP_CONNECT to the peer (ipd's SYN with its
  window-scale offer, and its ACK of the peer's SYN+ACK), and a reset
  for a segment no connection takes. It checks every IP, ICMP, UDP and
  TCP checksum in Python, makes sequence numbers relative to each
  connection's ISN and drops retransmissions. The expectation was
  written on 3948e9d and this branch matches it, one and three harts.
  The outgoing half came from review: dropping the window-scale offer
  from an outgoing SYN survived the first version and all of
  `tests/test_ip.py`, and fails this one.
- **Hostile frames** (`tests/test_ipd_hostile_frames.py`, from review):
  malformed TCP options, data offsets past the segment, IP header and
  total lengths at and past their edges, UDP lengths around the
  datagram's, a short ICMP message, a bare Ethernet header, a short ARP
  message and a whole-frame segment for no connection; ipd then still
  answers an ICMP echo and the UDP echo service, and the program's
  receive gets the last datagram. The battery is paced and each echo is
  asked up to five times, as the link can drop a frame in a burst.
  Passes on 3948e9d and on this branch.
- **Wrap sweep.** Every `+`, `-` and `*` on a value from a frame or a
  client, checked against the old code:
  IHL (at most 60, checked at least 20) and the total length (at least
  the IHL, at most the frame past Ethernet, so `total - ihl` cannot
  wrap); the UDP length (at least 8, at most the IP payload and
  `DATAGRAM_MAX`); the TCP data offset (at most 60, at most the
  segment, so the data length cannot wrap); option parsing (stops at a
  length below 2, steps of at most 255, reads past the header stay in
  the window); the MSS (an option of 0 is ignored, others capped at
  `MSS`); the window (a 16-bit field shifted by at most 14, below 2^30);
  acknowledgements and retransmitted data (`ack - una` above the flight
  is ignored, data already taken is dropped by `again < len`); refuse's
  length plus SYN and FIN; the admission check, now `free + (limit - n)
  <= reserved` rather than a subtraction from `reserved`; a client's
  read and write counts (over `usize` they are more than any ring
  holds); a client buffer plus a piece's offset (wraps past a word to an
  address the kernel refuses with E_FAULT, as before); deadlines
  (`Time::later` carries a wrapped low word into the high word, exact
  for any word of ticks). Three were found:
  - IP_LISTEN's limit: the low 32 bits were taken, so 2^32 + 1 listened
    with 1, and the limit was added to the others' before the compare,
    so 2^32 - 1 beside a limit of 4 wrapped to 3 and was taken. Fixed:
    a limit past a `usize` is past the room, and it is compared with
    what the others leave, never added. `test_a_listen_limit_past_32_
    bits_is_refused` was red, `[0, 0, 0, 0, 0]`, before the fix.
  - The RTO smoothing on words: `7 * srtt + r` leaves a word for a
    round trip past an eighth of the largest word (about 5.5 days of
    microsecond ticks), where the i64 did not. The sample is taken as 0
    to `RTTMAX` (that eighth); the RTO, clamped to `RTOMAX`, is the
    same. No test: a peer would have to hold a timed segment for days.
  - A ping's round trip past half of 3^27 ticks (44 days) is now the
    machine's wrapped difference, where the old code gave a value past
    a word. Not reachable in a test either.
  No panic is new: 3948e9d and this branch each have 12 `abort` sites,
  all index checks against `NP`, `NTCP`, `SLOTS` or `ARPS`, matching
  one for one. They sit in six functions here against five there only
  because `ipd_main` now inlines `Server::serve` and `tcp::serve` is
  out of line.
- **Spills in `Server::serve`.** On these types the httpd fetch rose
  0.6%: a trace of ipd's own instructions (the pc and its text, matched
  against the listing's ipd section, as programs from the disk share
  its addresses) put it in `tcp::serve`'s per-entry loops, inlined into
  `Server::serve`, whose counters the translator kept on the stack.
  `tcp::serve` is `#[inline(never)]` now.
- **Figures**, matched builds, seeds 1958, 2 and 3 identical: boot
  906,016 to 905,329 steps (-0.08%); `make benchmark` 162,675,583 to
  162,696,091 (+0.01%; it does not use the network); the 300 KB httpd
  fetch over loopback (#265's) 16,418,984 to 16,338,529 (-0.5%); ipd
  19,488 to 19,602 trytes of its two pages' 29,524, 9,922 spare.
