# 2026-12-24 · The pipe server in Tryst (#226)

`piped` is Tryst, `tryst/piped`, made as `tryst/netd` is ([The network
server in Tryst](2026-12-23-the-network-server-in-tryst.md)), and what a
caller sees is as it was: the protocol, the order a call is checked in,
held calls served in process order, and a read taking its trytes only once
its answer has arrived. `servers/piped/piped.s` keeps the start code, the
panic and `pp_receive`. A pipe's state (`pipe.tst`) and the calls that wait
(`held.tst`) are modules with tests that need no kernel.

**The tables are on the stack and the pipes' buffers on the heap,** which
the server makes once, before it registers. They were in the image. The
deepest stack is 5,202 trytes of the 9,840 there are (`tools/server.py`
checks it at each build).

**A write is copied straight into its pipe's buffer.** The assembly copied
it into a buffer of its own first and then into the pipe. The free part
counts for nothing until the pipe's count grows, so a copy that fails still
adds nothing.

**It is slower, and that was accepted.** `make benchmark` takes 4.8% more
steps, where the port was to stop at 1% and ask. Measured on one hart, with
detrytus 0a41a5d:

| | Assembly | Tryst |
| --- | ---: | ---: |
| `make benchmark`, steps | 147,824,273 | 154,987,765 |
| a write or a read of 5 trytes, steps | 2,182.5 | 2,328.9 |
| the same of 100 | 2,214.4 | 2,393.3 |
| the same of 243 | 2,180.0 | 2,324.2 |
| image, trytes | 6,548 | 2,002 |

The server's own steps in the benchmark about doubled, from 6.1 to 12.1
million. Much of that is the bounds of an array checked again for each field
of the same slot, and calls between small functions. The kernel takes about
1.3 million more: its copies have a short way to a process's first page,
where the assembly's own buffer was, and the heap is not in it. The bounds
are the compiler's to fix, for every server at once, so the hot loop did not
stay in assembly (sgaduuw/detrytus#234). These were tried, with detrytus
4b53dc1:

- One record for each process's call, not an array for each field, and
  passed `inout` with its pipe, so that its bounds are checked once: this
  and an enum for how far a call got took the benchmark from 159.3 to 155.1
  million.
- To look at the new call alone first, and at the others only if it moved,
  was slower (158.1 million).

**A call that is over must be forgotten.** SIGPIPE goes to a process by its
number, so a call kept after its answer, or after its process ended, would
have the server signal whoever has the number when the pipe's reader goes.
The assembly was right too, but no test saw it. The three `..._gets_no_sigpipe`
tests of `tests/test_pipes.py` do now, one for each way a call ends: its
answer, a caught signal, its process's end. A process killed while the
server is at work on its call has tests as well: a reader between the copy
and the answer, which [A failed pipe read or write takes or adds
nothing](2026-12-03-a-failed-pipe-read-or-write-takes-or-adds-nothing.md)
left untested, and a caller of `PP_PIPE` between its two descriptors.
