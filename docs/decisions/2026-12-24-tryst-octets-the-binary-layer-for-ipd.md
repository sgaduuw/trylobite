# 2026-12-24 · tryst/octets, the binary layer for ipd (#371)

ipd reads every frame through trynum's `B32`, and Tryst has no binary
types (detrytus docs/tryst.md section 3), so ipd cannot move to Tryst
([The assembly servers go straight to
Tryst](2026-12-23-the-assembly-servers-go-straight-to-tryst.md)) until
something reads its headers. `tryst/octets` is that, and only that:

- **`field`**: an octet, and big-endian fields of 1 to 4 octets, over a
  `[Tryte]`, bounds-checked by Tryst's indexing. They replace
  `Frame::get_n`, `put_n` and `ip_order.s`.
- **`u32`**: `U32`, a Word from 0 to 2³² − 1 behind a private field,
  with `wrapping_add`, `wrapping_sub` and checked (`new`) and wrapping
  (`wrap`) conversions, and no operators, so a sequence number is never
  added with a bare `+`.
- **`sum`**: the Internet checksum over `builtin::bsum`, which
  sgaduuw/detrytus#232 asked for and #233 added; the pseudo-header is
  ipd's, summed into the start. The start is a `U32`, because `bsum`
  takes it modulo 2³² and 2³² is not 0 modulo 65,535: a Word start
  past the range would give a checksum RFC 1071 does not.

**A crate, not a trystd module**, because servers do not link trystd.
Named with `--crate`, as fsd names tryfs. It makes no kernel calls, so
programs can reach it through trystd later.

**Not B32.** ipd uses `B32` for fields, sequence numbers, one prefix
match by shifting and one 16-bit counter. Bitwise operations, rotations,
multiplication and `B64` are left for trycrypto and tryssh, when they
move.

**`%` keeps the dividend's sign** (detrytus isa.md 7.1, `rem`), so
`a - b` modulo 2³² with `b > a` would come out negative. `u32::low`
adds the modulus back, and every wrap goes through it; a test checks
both sides of 0 and of 2³² − 1.

**A field read is plain Tryst, a tryte at a time.** Measured
2026-12-24 (detrytus `--stats`, at detrytus.rev 0a41a5d, 10,000 reads
in a loop at the offset `i % 60`): `get_n` costs 30, 40 and 50 steps
more than reading one tryte at that offset, for 2, 3 and 4 octets,
where `bldnh` and `bldn` are one instruction. The baseline matters: a
reviewer's loop at a constant offset measured 84 more for four octets,
since a constant index is cheaper than the one compared against. How
many fields ipd reads a frame, and so what that costs a frame against
the 3,000 to 6,000 steps a network call takes ([The network server in
Tryst](2026-12-23-the-network-server-in-tryst.md)), is not measured:
whether the fields earn a builtin is decided at ipd's port, by
measuring a frame there.

**`get` reads a tryte as it is, as `bldn` does**, with no check that it
holds an octet: the device puts only octets in a frame. `get_n` wraps
its result, so a `U32` stays in range whatever the trytes held, and
`bsum` takes each tryte modulo 256.

**Not covered: `Frame::tget_n` and `tput_n`**, which `udp.rs` uses
three times (`address` and `out`) to read the address and port a
client's send gives as trytes, each with its sign, as the assembly
server read them. That is ipd's interface to its clients, not network
data, so it stays with ipd's port.
