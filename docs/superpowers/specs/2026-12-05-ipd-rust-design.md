# ipd in Rust, with page-sized frames and window scaling (#189)

## Why

httpd serves at 28.7 guest steps a byte (with the wide `ip_sum`), and
most of what is left is paid once a frame: system calls, scheduling, a
segment's TCP work. detrytus now carries frames of up to a page
(19,683 octets) and `--net user` scales TCP windows. Using them needs
TCP buffers bigger than ipd's block windows hold, window scaling and a
new frame layout, all in 3,235 lines of assembly. Eelco chose to port
ipd to Rust with those features, rather than add them in assembly
first.

## Goals

- ipd as a Rust server, built the way fsd is.
- Frames up to `FRAME_MAX` = 19,683; an MSS of 19,629.
- TCP window scaling (RFC 7323) when the other end offers it.
- TCP buffers on the heap, sized for several page-sized segments.
- The `IP_` interface unchanged: every client (trystd, nc, httpd, sshd,
  dhcp, ...) works as it is.
- Steps a byte served lower than 28.7, measured as for #191.

## Non-goals

- Larger UDP datagrams: `DATAGRAM_MAX` stays 1,472, so the UDP API and
  the Rust clients' buffers don't change.
- New TCP behaviour beyond scaling: no delayed ACK, SACK, reordering,
  TIME-WAIT. Those can come later, in Rust.
- Zero-copy page handoff between ipd and netd. Page-sized frames make
  it possible later.

## Anti-goals

- A port that is slower per byte than the assembly. fsd's port was much
  slower at first (CONTEXT.md, the fsd Rust entries). The hot loops
  stay in assembly from the start.
- Changing what clients see: errors, blocking, ordering.

## Approaches

1. **Rust for the protocol, assembly leaves for the per-byte loops
   (chosen).** `ip_sum` and `ip_tcopy`/`ip_tshift` stay as
   hand-written leaves, called from Rust as fsd calls `fs_sum` and
   `fs_copy`. Everything else moves to Rust. fsd showed the per-byte
   work is where Rust code costs most.
2. **Everything in Rust.** Simpler build, but the checksum and copies
   would cost several times more steps a byte. Rejected for the
   anti-goal.
3. **Keep the assembly and add the features.** Eelco rejected this.

## Design

**Build.** A `user/rust/ipd` crate (`no_std`, `staticlib`,
`opt-level = "z"`, `panic = "abort"`), translated by `tools/server.py`
made general over crate, entry and prefix (`ip$`). `trystd/build.rs`
gives the crate the same constant widths as fsd. `user/ipd.s` becomes a
wrapper like `user/fsd.s`:
- the entry, which sets up the stack;
- the system call stubs;
- word-aligned buffers;
- `.include`s of the assembly leaves (`user/ip_sum.s`, `user/ip_copy.s`)
  and of `ipd-rust.s`.

ipd's image grows past a page. The image-size handling in `shell.s` and
`tests/kernel.py`, which today special-cases fsd, becomes general.

**State.** One `Server` struct on the heap (`SYS_BRK`), as fsd has it:
- the ARP cache, the UDP ports and slots and the TCBs;
- the per-process tables, sized by NPROC at start as today.

**Memory map.**
- Window 0 is the frame being sent and window 1 the frame received:
  each is a page, starting a word, so netd's copies take the kernel's
  word path.
- Window 2 holds the ten UDP slots.
- Each connection's send and receive buffers come from the heap. They
  are taken when a connection first opens and kept on a free list for
  the next one. The heap only grows, up to the high-water mark of
  connections open at once.

**TCP.**
- MSS 19,629; the most a segment carries is min(ours, theirs).
- A buffer each way is 4 pages (78,732 octets, four full segments).
- Our window scale is 2 (the field counts 4 octets, so 262,140 at most).
  We send the option on our SYN, and on a SYN+ACK when theirs had one.
  Scaling applies only when both SYNs carry it; a SYN's own window is
  never scaled.
- The rest keeps what the assembly does, behaviour for behaviour:
  - handshake both ways and the MSS option;
  - go-back-N with the RTO from RFC 6298 and Karn's rule, 6 tries;
  - the zero-window probe, FIN, shutdown and linger;
  - RST both ways, listen and accept, the echo service on port 7;
  - an immediate ACK for each segment that carries data.

**Constants.** `FRAME_MAX` becomes 19,683 in `include/layout.s`. The
`DATAGRAM_MAX` assert becomes "at most what a frame carries". netd only
needs its receive size check, as its buffers are already a page.

## Testing

- The existing suites are the contract:
  - `tests/test_ip.py` (30 tests) and `test_wide_time.py`;
  - httpd, ssh, telnet and dhcp, which boot `shell.s`;
  - `test_net.py`.
- They must pass unchanged, except tests tied to assembly internals:
  - `test_ipd_sum.py` and `test_ipd_copy.py` take their routines from
    the new leaf files;
  - `test_ip.py`'s `TBUF = 3*1460` follows the new buffer size.
- New tests:
  - a TCP transfer with page-sized segments, using a scaled window;
  - a peer without window scaling still works, unscaled;
  - a peer with a 1,460 MSS still gets 1,460-octet segments;
  - frames up to `FRAME_MAX` pass through netd.
- Measured with `http.sh` and the live profile, against main at the
  time. Also checked: ipd's image size and its stack depth from
  `server.py`'s check.

## Delivery

1. detrytus PR: page-sized frames and NAT window scaling (committed
   locally, `feat/page-sized-frames`).
2. trylobite PR: the wide `ip_sum` (committed locally,
   `perf/189-wide-sum`). It ships a gain now, and the port keeps it as a
   leaf.
3. trylobite: pin detrytus once 1 merges, then the Rust ipd with the
   features as one PR on top.

## Left to the builder

- How `Server` is split into modules (arp, ip, udp, tcp, dispatch).
- Names in the crate, and whether a small shared `no_std` crate for the
  syscall stubs is worth it now, with fsd and ipd both needing it.
- Tuning `opt-level` per crate if step counts call for it.
