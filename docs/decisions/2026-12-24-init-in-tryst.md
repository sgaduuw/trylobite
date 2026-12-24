# 2026-12-24 · Init in Tryst (#226)

`init` is Tryst, `tryst/init`, made as `tryst/consd` is ([The console server
in Tryst](2026-12-24-the-console-server-in-tryst.md)), and what a user sees
is as it was, but for one message (below). `servers/init/init.s` keeps the
start code, the panic, the system call and the list of which program of the
image each server is, which only `shell.s` knows. Reading `/etc/init`
(`table.tst`), counting a child's starts (`child.tst`) and putting a message
together (`line.tst`) are modules with tests that need no kernel.

**The rules were tested before the port.** Each of 134 rules of the assembly
was broken in turn, and the tests missed 45. Of those, 31 have a test now.
The other 14 nobody outside init can see, such as closing a descriptor that
is empty already.

**A message named the wrong program.** With more programs in `/etc/init`
than init has room for, the assembly read the name of the one it left out
from a register that nothing had set. That was fixed first, in the assembly,
with a test.

**A panic ends init, and nobody starts it again.** The kernel treats process
0 as any other: it prints `process 0 exited with code 101`, and what init
started runs on, but nothing that ends is started again, and when the shell
exits the programs are not ended: the machine powers off only if `/etc/init`
named none that goes on running. A fault in the assembly did the same.
Whether the kernel should stop the machine instead is not decided here (what
programs do when told to end is: [Programs save when told to
end](2026-12-24-programs-save-when-told-to-end.md)).

**A 0 in `/etc/init` ends a word.** To the assembly it ended the line, or
between lines the text. `tools/fs.py` refuses a file with one.

**`/etc/init` is read a piece at a time.** `Table.take` first took one code
point a call and returned what it meant, as a value of five words: a boot
cost 107 thousand steps more than with the assembly. It now takes a piece of
the file and returns only when a line says something, and a boot costs 18
thousand more.

**Measured** on one hart, seed 1, with detrytus 027d205:

| | Assembly | Tryst |
| --- | ---: | ---: |
| boot, then `exit`, steps | 1,425,652 | 1,443,554 |
| of those, init's own | 23,460 | 44,039 |
| a session that kills a program, steps | 3,655,037 | 3,674,301 |
| one that kills `piped`, steps | 4,593,074 | 4,616,146 |
| one that kills `fsd`, steps | 5,940,535 | 5,963,834 |
| `make benchmark`, steps | 155,051,180 | 154,725,404 |
| image, trytes | 3,255 | 5,978 |

The deepest stack is 1,611 trytes of the 9,840 there are (`tools/server.py`
checks it at each build), and there is no heap.
