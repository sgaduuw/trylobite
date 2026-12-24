# 2026-12-24 · The IP server in Tryst, and the Rust one removed (#385)

`ipd` is Tryst, `tryst/ipd`, on the binary layer of
[tryst/octets](2026-12-24-tryst-octets-the-binary-layer-for-ipd.md), and
its protocol is the Rust server's down to the order in which a call is
checked and the value each reply carries: ARP, IPv4, ICMP echo, UDP and
TCP, with the same tables, timers and windows. `servers/ipd/ipd.s` is the
start code and what the section takes of its host: `tryst_panic`, the
receive and the two-word call (Tryst returns one word, these return
several), and the clock reads (Tryst has no CSR builtin). The Rust server,
its crate and its assembly leaves are gone, as the Rust fsd went ([The
Rust fsd removed](2026-12-22-the-rust-fsd-removed.md)).

**The server's state is one record in the heap,** reached by a raw
pointer, as fsd's is: Tryst cannot store a reference, so the Rust's
`&'static mut` tables became arrays inside each module's part of
`Server` (`arp`, `udp`, `tcp`), each filled by its own `init`.

**What needs no kernel is in files of its own** (`arp_cache.tst`,
`ipv4.tst`, `ports.tst`, `tcb.tst`, `calls.tst`, `time.tst`), because a
module that says `use Server;` cannot be mounted by the test root, which
has no `Server`. Those files cannot name `lib.tst`'s `Time` either, so the
tables that hold deadlines take it as a type parameter: `Time` in the
server, a `Word` in the tests. The clock comes into `tcb.tst` as closures,
read at the points the Rust read it. 46 tests, in 635,710 steps.

**Ported in parallel against a fixed contract.** The modules call each
other (udp and tcp send through ip and arp, ip hands frames to udp and
tcp), so the signatures each takes of the others were written into the
stubs first, from the Rust, and three ports (arp and ip, udp, tcp and
held) were written at once against them. None had to change.

**Measured** (2026-12-24, detrytus 0a41a5d):

| | Rust | Tryst |
| --- | ---: | ---: |
| image, trytes (start code to the image's end, in `shell.s`) | 19,542 | 30,462 |
| deepest call chain, trytes of stack | 2,376 | 654 |

The image is the larger by more than half, so the server takes one page
more than it did, which `tests/kernel.py` counts twice (the image, and
the process). Throughput is not measured: two runs of `make httpbench`,
`main` and this branch alternated, varied eightfold between rounds of the
same build on a loaded host (load average 2.6 to 13.9), so no figure from
them is quoted. Steps a call, as [The network server in
Tryst](2026-12-23-the-network-server-in-tryst.md) measured them, are to be
taken on a quiet host.

**Gone:** `servers/ipd/src` with `Cargo.toml` and `Cargo.lock`, the
leaves `ip_sum.s`, `ip_copy.s`, `ip_order.s` and `ip_rt.s` (LLVM's mem*
runtime, which only the translation called), their tests
(`test_ipd_sum.py`, `test_ipd_order.py`, `test_ipd_copy.py`,
`test_ip_rt.py`) and `test_ipd_calls.py`, which read the translation's
calls. With no Rust server left, `tools/server.py` lost its Rust build
(`RustServer`, the IR picking, the prefixing) and builds every server
from Tryst. **Stayed:** `crates/trysys` and `crates/trynum`, which trystd
and the other crates build on; `lib/rust-sys.s`, which every Rust program
includes; the stack walk's mode for headerless assembly, which reads the
host's leaves; and the tests over the wire (`test_ipd_wire.py`,
`test_ipd_hostile_frames.py`, `test_tcp_*.py`), unchanged.

**Tests.** `make clean`, `make all`, `make tryst-test`, then the suite
(`uv run pytest -n auto --dist worksteal`): 3,529 passed.
