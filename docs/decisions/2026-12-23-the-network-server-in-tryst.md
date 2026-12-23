# 2026-12-23 · The network server in Tryst (#226)

`netd` is Tryst, `tryst/netd`, made as `tryst/diskd` is, and its protocol
is as it was, down to the order in which a call is checked: the handle, the
length, the link. `servers/netd/netd.s` keeps the start code, the panic and
`nt_receive`. The calls that wait (`queue.tst`, one for sends and one for
receives), the send in flight (`flight.tst`) and the frame that has come
(`arrival.tst`) are modules with tests that need no kernel.

**No register is read only for what the read does,** so the loads the
compiler may drop ([The disk server in
Tryst](2026-12-23-the-disk-server-in-tryst.md)) are none of this
server's.

**No fences, as before.** detrytus' docs/platform.md asks for a fence
between a frame and the command that hands it over when harts run in
parallel. The assembly server had none and neither has this one, nor the
disk server: to be settled for both at once, not inside a port.

**A process's own sends are dropped when it ends, and no test on the
machine sees it:** the unit tests cover the queue and the flight, not that
`notice` tells them. A process's number comes round again only after every
other has been used, when a send is long over; a read can wait that long,
and `tests/test_net_ended.py` has one do so.

**Measured** (one hart, a lone client, a loopback link, realistic
latency, steps a call, the server's and the caller's):

| | Assembly | Tryst |
| --- | ---: | ---: |
| address | 2,074 | 2,093 |
| listen | 1,844 | 1,955 |
| send, 25 octets | 3,049 | 3,308 |
| send, 1,514 octets | 3,515 | 3,774 |
| send and receive, 25 octets | 5,322 | 5,718 |
| send and receive, 1,514 octets | 5,788 | 6,184 |
| image, trytes | 3,758 | 2,192 |

The extra 7 to 9% of a send is calls between small functions and the
registers they save. A listener kept as a number and not an `Option`, and
a queue not asked when it is empty, took 28 steps off a send together, and
were not worth the plainer code. The image had 2,934 trytes of tables in it.
