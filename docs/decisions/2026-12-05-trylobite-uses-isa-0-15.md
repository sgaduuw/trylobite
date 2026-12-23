# 2026-12-05 · trylobite uses ISA 0.15 (#189)

detrytus #108 carries out ISA 0.15: block operations that move, fill or
checksum a whole buffer in one instruction (`tmove`, `tfill`, `bsum`,
`wsum`, a page of trytes a step, stopping and starting again between
units), loads and stores in network order (`bldn`, `bldnh`, `bstn`,
`bstnh`) and `lwm`/`swm` for runs of registers. The pin moved to
e94591b and trylobite now uses all of them where a loop did the work.

- **Copies and fills are `tmove` and `tfill`.** The kernel's memcpy,
  memmove and memset, the Rust programs' (`lib/rust/start.s`), the file
  and IP servers', ipd's `ip_tcopy` and the pipe server's `pp_put`. Each
  keeps its contract: memcpy returns dst, so it moves a copy (a block
  operation moves its own registers), and memmove is the same three
  instructions, as `tmove` copies as through a temporary whatever the
  overlap. Alignment no longer matters to a copy; the layouts that put
  buffers on words for the old memcpy stayed.
- **The checksums are `bsum` and `wsum`, bit for bit.** `ip_sum` is
  `bsum`, then the fold it still needs when there are no octets (a
  starting sum past 16 bits comes back as it went), then 65,535 less.
  `fs_sum` is `wsum` over the words before `skip`, one doubling for it
  and `wsum` over the rest, so no sum on disk changes.
- **TCP data must be octets, and now fails whole when it is not.** A
  client's write goes into the send ring and on into frames as it is.
  Before, `ip_tcopy`'s `bld`/`bst` turned most trytes that are not
  octets into wrong octets and the segment went; now `tmove` carries
  them whole, the network device refuses a frame holding one (detrytus
  platform.md), and every segment carrying it is sent again until the
  writer gets `E_TIMEDOUT`. Neither was a contract; Eelco ruled to
  document it rather than add an error (include/layout.s, docs/kernel.md:
  a connection carries octets). UDP already sent a client's trytes as
  they are, so a datagram holding one is `E_IO`, as it was. `ip_sum`
  counting such a tryte mod 256 shows nowhere: a frame holding one never
  leaves, and received frames are octets.
- **A trap saves and restores with `swm` and `lwm`.** The record already
  kept register r at 3 * (r + 13), so ktrap stores `sp` to `t6` in one
  (sp's slot holds the record's address until the user's sp replaces
  it, as before) and resume loads them in one.
- **Header fields are `bldn` and `bstn`.** Rust cannot emit them, so
  `Frame::get_n` and `put_n` call two leaves (`user/ip_order.s`). It
  was worth the call: ipd's own steps fell by a third.

Measured as for #191 (the host's curl fetching 1,476,822 bytes over
`--net user --forward --live`, a profiling detrytus e94591b without the
JIT, matched builds): steps a byte served, with httpd's CHUNK at 19,629
(#195, main 0834730), 11.2 on main, then 7.1 with the copies (the
kernel's memcpy 2.92 and `ip_tcopy` 0.82 to under 0.01), 4.3 with the
checksums (`fs_sum` 1.69 and `ip_sum` 0.96 to under 0.01), 4.1 with the
trap (ktrap and resume 0.55 to 0.40) and 3.9 with the header fields
(ipd 0.63 to 0.42). With CHUNK 2,187 (main 59a7e71) the same changes
take 21.5 to 12.2, where the cost a write left is the kernel's. What is
left at the top: the disk server's `dk_next` (0.28), fsd's `fs_find`
(0.27), the kernel's `Proc::of` (0.24), resume (0.23) and ktrap (0.17).

**Tests.** The copy, sum and drift tests pass as they were. New:
`ip_tcopy` up over itself (the old one got 3,264 trytes wrong there),
`fs_sum` over 7,000 words and `ip_sum` over two pages and an octet,
where the block operations stop and start again inside the buffer,
every register through a system call and a preemption (it fails with
t6 left out of the save or the restore), and the header leaves at every
residue mod 3. Two tests were tuned to what things cost: a command
costs 650,000 to 800,000 ticks now, not 1,300,000, so `test_svctl`'s two
stops sleep 1,300,000, which holds for any cost from about 250,000 to
1,600,000 and checks what it did; and top's first screen may come
before the shell waits for it, so that screen's task line now also
takes the shell ready, or running on another hart (the second screen
is checked as before).
