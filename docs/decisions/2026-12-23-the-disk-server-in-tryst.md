# 2026-12-23 · The disk server in Tryst (#226)

`diskd` is Tryst, `tryst/diskd`, the first server to go there from
assembly. Its protocol is as it was. `servers/diskd/diskd.s` keeps the
start code, the panic and `dk_receive`, since `SYS_RECEIVE` answers in six
registers; every other call answers in `a0` alone and is `builtin::sys`,
in place. The calls that wait and the command in flight are modules of
their own (`queue.tst`, `flight.tst`) with tests that need no kernel: a
process that ends with a command in flight, and another given its number,
is a case no test on the machine reaches.

**The device's registers are plain loads and stores through a pointer.**
The compiler keeps every store, and never reuses a load through a pointer,
but it drops a load whose result nothing uses. The disk server has none of
those; a server that reads a register only for what the read does needs
more. This is from the back end (`rust/tc/src/alloc.rs`), as detrytus'
docs/tryst.md says nothing of it yet.

**Each Tryst server has its own `tryst_panic`.** The compiler calls it by
its bare name, and the image has one symbol table, so the disk server's
panic would have jumped to the file server's address, in a process with
other code there. `tools/server.py` puts the name under the server's prefix
(`fs$tryst_panic`, `dk$tryst_panic`).

**The queue is on the stack,** a local of `serve`, not in statics, so that
the server's state is reached without `unsafe`. It is 2,241 trytes of the
9,840 the first page's lower half has, and the build checks that the
deepest call fits; the server maps no other stack page.

**Measured** (one hart, a lone client, steps a call, the server's and the
caller's):

| | Assembly | Tryst |
| --- | ---: | ---: |
| `IO_READ` | 3,452 | 3,500 |
| `IO_WRITE` | 3,454 | 3,504 |
| image, trytes | 2,728 | 1,412 |

The image had the queue's 2,187 trytes of tables in it.
