# 2026-12-24 · The console server in Tryst (#226)

`consd` is Tryst, `tryst/consd`, made as `tryst/piped` is ([The pipe server
in Tryst](2026-12-24-the-pipe-server-in-tryst.md)), and what a caller sees
is as it was. `servers/consd/consd.s` keeps the start code, the panic and
`cn_receive`. The reads that wait (`readers.tst`), what is typed and not yet
read (`typed.tst`) and who has the console (`foreground.tst`) are modules
with tests that need no kernel.

**The rules were tested before the port.** Each of 77 rules of the assembly
server was broken in turn, and the tests that use the console noticed 37.
Of the other 40, 25 have a test now, most of them in
`tests/test_console_foreground.py`: that a Ctrl-C typed while nobody reads
ends a running foreground was one. Three are the ring's, which
`typed.tst`'s own test holds. The last 12 no caller can see, such as the
refusal of a handle the server never gave, which the kernel never sends.

**A code point is taken once its reader has it.** The assembly took the code
points first, and put them back when the reader had gone or its buffer was
bad. The Tryst server looks at them, answers, and only then takes them, so
there is nothing to put back.

**It needs no fences.** The console has no DMA: each code point goes through
a register, and the server shares no memory with the device ([The drivers
fence RAM against their
devices](2026-12-24-the-drivers-fence-ram-against-their-devices.md)).

**The output register's address is a field, not a constant.** The compiler
loads a constant again each time round a loop, two steps for an address this
size, and the loop that prints is four steps a tryte without it.

**Measured** on one hart, with detrytus 0a41a5d:

| | Assembly | Tryst |
| --- | ---: | ---: |
| `make benchmark`, steps | 154,987,765 | 155,051,046 |
| a write of 1 tryte, steps | 2,666 | 2,756 |
| the same of 243 | 3,634 | 3,724 |
| the same of 1,000 | 8,450 | 8,756 |
| getc with input waiting, steps | 6,671 | 2,490 |
| image, trytes | 4,012 | 2,581 |

A getc is cheaper because the server knows how many reads wait: the
assembly looked for them in all 243 slots, up to three times a getc. The
deepest stack is 2,589 trytes of the 9,840 there are (`tools/server.py`
checks it at each build); the tables are on it, and the buffers on the heap.
