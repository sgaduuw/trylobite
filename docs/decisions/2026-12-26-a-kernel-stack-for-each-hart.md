# 2026-12-26 · A kernel stack for each hart (#234)

The first step of splitting the kernel lock
(docs/superpowers/specs/2026-12-26-kernel-lock-split-design.md, A1). Under
the one lock nothing changes in behaviour; this is what every later step
needs, whatever the locks.

**Each hart has its own kernel stack.** The harts shared one, in the top
of the kernel's data page, which only the hart holding the lock used. A
hart that runs kernel code without the lock needs its own. They are one
page, `P_KSTACK`, right after the kernel's page tables, cut in nine
stacks of 2,187 trytes (3^7, so `shi` by 7 finds a hart's), reached
through the direct map. Every entry to the kernel sets `sp` from `tp`:
`li sp, kstack_mid`, then `shi t0, tp, 7` and `add sp, sp, t0`, and
tools/stack.py takes that sequence, and only it, as a new stack, as it
took `la sp` before.

The spec took the page in `pages::init`, at boot; it is fixed instead,
because `kentry` needs a stack before it can call `pages::init`. The
program images start a page later (`P_PROG0`), so a machine has one page
less for processes: the shell's test of `ps` among many users starts nine
jobs where it started ten, which no longer left `ps` its memory.

**No guard word.** The spec asked for one at each stack's bottom, as the
deepest kernel call was not known. It is: tools/kernel.py already fails
the build if the deepest chain of calls through the kernel's Rust and
Tryst, with the assembly's largest frame twice, could pass `KSTACK_ROOM`,
and interrupts are off in the kernel, so nothing nests. That chain is
1,440 trytes of a budget of 2,144 (make kernel, 2026-12-26).

**`kputn` keeps its digits on its frame**, where they were in `numbuf`, a
global every hart shared.

**The lock word says which hart holds it**: its tables entry plus one, 0
when free. Taking it while holding it, or giving it while another hart
holds it, is a panic that says which, rather than a hart asleep forever
or two harts in the kernel. It costs a compare at each take and give, in
every build: the kernel's assembly has no debug switch.

**What it costs.** At one hart, `make benchmark` takes 0.22% more steps
(77,538,700 on main, 77,707,191 here): the holder checks and the two
instructions more at each entry. httpbench on coruscant (2026-12-26, seed
340, 7 rounds) shows no change at 1, 3 or 6 harts beyond the passes'
spread, about 1%. A first pass had the branch 2% low at 3 harts; three
more, alternating with main and with a build without the give's check,
put it in the host's noise, which the control build of each pass moved
with.

**Left for later steps:** the lock routine taking a lock's address, lock
ranks and the order check, and counting each lock's waits come with the
second lock (B1), when there is an order to check; the hold probe's
tables a hart each when holds can overlap (phase C). Each hart's own
stack is not testable while the one lock holds: two harts sharing one
would still never use it at once.
