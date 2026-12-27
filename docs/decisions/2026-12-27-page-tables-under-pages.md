# 2026-12-27 · Page tables under PAGES (#234)

The second step of phase B of splitting the kernel lock
(docs/superpowers/specs/2026-12-26-kernel-lock-split-design.md, B2):
every entry of a user leaf table, and the fields that count what a
process has mapped (`PCB_STACK`, `PCB_HEAP`, `PCB_MAPPED`), are
written under `PAGES`, as if `K` were gone. `K` still makes the kernel
correct.

**One entry writer.** `space::put` stores a leaf entry under `PAGES`,
and only into an entry that is 0. Two callers reach it: `map`, for
every page a process gets (its image's, its stack's, its windows', its
heap's), and `map_device`, for a driver's registers
(`devices::drive`). A build with checks asserts in `put` that `PAGES`
is held. The fields go up through `raise`, which takes the higher of
what is there and what is asked, under `PAGES`, and gives the result:
`brk` answers with the break as it is, not as it asked.

**Pages are cleared outside the lock.** `map` is handed a page that
`pages::alloc` already took and cleared, and installs it in one short
hold. Two threads of one process growing the same entry at once (a
stack, a heap or a window) each clear a page, and the one whose entry
comes second finds the entry taken and gives its page back. The
reservation stays balanced: every reserved page is either mapped or
freed, and freeing counts it free again. For that, `stack_to` maps
from the stack size its caller reserved from, not from `PCB_STACK` as
it is by then: read again, a stack another thread grew meanwhile would
leave the reservation neither taken nor given back (the fresh review
found it; tests/test_page_tables.py makes that race too). The
alternative, one `PAGES` hold over the whole grow, clears included, is
simpler, but once `K` goes it would make every page take on every hart
wait behind another hart's clear.

**Release order.** An entry goes only from 0 to a page while the
process lives (design 3.2), so a reader that takes no lock and finds
it non-zero has found it for good: `mem::lookup`, which A3's copies
already run without `K`. `put` stores the entry with `fence w, w`
before it (`kstore_rel`, kernel/rt.s), so the page's clear or copy is
seen before the entry; the reader's use of the entry as an address is
ordered after its load (detrytus isa.md 5.5, rule 7).

**The other fields are not locked.** `make` writes the root and mid
entries and sets `PCB_ROOTPG`, `PCB_MIDPG`, `PCB_LEAFPG`, `PCB_PTBR`,
`PCB_USERPG` and `PCB_IMAGE` once, on a record no other hart can reach
yet, and `spawn::claim` clears the three counted fields with the rest
of the record before then; nothing changes the others until
`space::free`, when no thread of the process is left. The design table
puts all of them under `PAGES`; set once before publication, they need
no lock.

**Testing the races.** Under `K` no two threads can race, so
tests/test_page_tables.py makes each race by patching the compiled
kernel: a `window` that does not look first maps a window that is
already there, and one page must be gone, not two (against main's
`map`, which stored over the entry, two are); and another thread's
whole stack grow runs between a grow's reserve and its map, and no
more pages may go than without it.

**What it costs.** MEASURED, laptop, detrytus a193b20, 2026-12-27:
`make benchmark` takes 79,874,252 steps at ab3f7ca against main's
79,855,824 (0.02% more). The writers are off a trap's path, so
httpbench was not run.

**Page walks, closed after B2.** Under detrytus 0.18 a hart's walks
were sure to see a store only after it ran `fence.vm`, and the kernel
runs one only for a reused slot (`resume`). So a walk could miss a
newly mapped entry, on another hart or on the one that mapped it, and
fault; `space::fault` then ended the process unless the address was in
the stack's reach and past `PCB_STACK`. `K` never covered this: it
orders nothing for a walk. detrytus 0.19 (its PR #243) makes a word
store that makes an entry valid reach every hart's walks, bringing the
stores before it along, after finitely many misses (isa.md 5.5 and
9.7); `put`'s release store is the ordering it asks for.
`space::fault` now resumes a load or store page fault on an address
whose leaf entry is nonzero, since every user leaf entry lets user
code load and store, so no such fault is real (`mapped`,
tests/test_page_tables.py).

Two limits, left for later. A fetch fault is not retried: code from a
page mapped since needs `fence.i` anyway, and no program runs any. And
`fault` reads the entry, then `PCB_STACK`, with no lock: once it runs
without `K` (phase C), another thread may map a stack page and raise
`PCB_STACK` between the two reads, so the process ends. Under `K` the
two cannot interleave.
