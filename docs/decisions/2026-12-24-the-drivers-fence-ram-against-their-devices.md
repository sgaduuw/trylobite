# 2026-12-24 · The drivers fence RAM against their devices (#279)

detrytus isa.md 5.5 orders a hart's RAM accesses against a device's
registers only by a fence, and neither driver had one. Each now gives a
command (`fence rw, o` first) and reads a status (`fence i, rw` after)
through one function each, and through nothing else. The issue asked for
`fence o, w` after a command too, before its buffer is used again: neither
driver uses one again before it has read the status that says the command
is done, so the fence there does. The IP server, which the issue names,
touches no register: its frames go by calls to the network server.

**It mends nothing that can be seen today.** Rounds mode orders
everything, and parallel mode takes one lock for every device access,
which is more than the ISA promises (detrytus docs/platform.md, Fences).
So no run can test it, and `tests/test_driver_fences.py` reads the code.

**The kernel needs none.** Of its own device writes, those that ring or
start another hart are the ones with something in RAM to find, and that
hart takes the kernel lock before it looks.

**In assembly, for want of a word in Tryst,** whose only fences come with
its atomics and are of `r` and `w`, not of device accesses. The compiler
copies a small function into its caller, but not one that calls assembly,
so each access costs two calls. A `builtin::fence` would make that one
instruction; it is the language's to have, and the owner's to decide.

**Measured** (one hart, a lone client, steps a call, the server's and the
caller's):

| | Before | After |
| --- | ---: | ---: |
| `IO_READ` | 3,500 | 3,544 |
| `IO_WRITE` | 3,504 | 3,548 |
| send, 25 octets | 3,308 | 3,374 |
| send and receive, 1,514 octets | 6,184 | 6,351 |
| `make benchmark` | 147,632,823 | 147,768,230 |

The benchmark's is 0.09% more. A fetch of 1,476,822 octets from httpd is
within its noise: three runs of each, 7.7 to 10.8 a second after and 7.0
to 10.4 before.
