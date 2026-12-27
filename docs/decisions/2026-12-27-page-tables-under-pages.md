# 2026-12-27 · Page tables under PAGES (#234)

The second step of phase B of splitting the kernel lock
(docs/superpowers/specs/2026-12-26-kernel-lock-split-design.md, B2):
every user page table entry, and the fields that count what a process
has mapped (`PCB_STACK`, `PCB_HEAP`, `PCB_MAPPED`), are written under
`PAGES`, as if `K` were gone. `K` still makes the kernel correct.

**One entry writer.** `space::put` stores a leaf entry under `PAGES`,
and only into an entry that is 0. Two callers reach it: `map`, for
every page a process gets (its image's, its stack's, its windows', its
heap's), and `map_device`, for a driver's registers
(`devices::drive`). A build with checks asserts in `put` that `PAGES`
is held. The fields go up through `raise`, which takes the higher of
what is there and what is asked, under `PAGES`.

**Pages are cleared outside the lock.** `map` is handed a page that
`pages::alloc` already took and cleared, and installs it in one short
hold. Two threads of one process growing the same entry at once (a
stack, a heap or a window) each clear a page, and the one whose entry
comes second finds the entry taken and gives its page back. The
reservation stays balanced: every reserved page is either mapped or
freed, and freeing counts it free again. The alternative, one `PAGES`
hold over the whole grow, clears included, is simpler, but once `K`
goes it would make every page take on every hart wait behind another
hart's clear.

**Release order.** An entry goes only from 0 to a page while the
process lives (design 3.2), so a reader that takes no lock and finds
it non-zero has found it for good: `mem::lookup`, which A3's copies
already run without `K`. `put` stores the entry with `fence w, w`
before it (`kstore_rel`, kernel/rt.s), so the page's clear or copy is
seen before the entry; the reader's use of the entry as an address is
ordered after its load (detrytus isa.md 5.5, rule 7).

**The other fields are not locked.** `make` sets `PCB_ROOTPG`,
`PCB_MIDPG`, `PCB_LEAFPG`, `PCB_PTBR`, `PCB_USERPG` and `PCB_IMAGE`
once, on a record no other hart can reach yet, and nothing changes them
until `space::free`, when no thread of the process is left. The design
table puts all of them under `PAGES`; set once before publication, they
need no lock.

**Testing the race.** Under `K` no two threads can race to one entry,
so tests/test_page_tables.py makes the race: a kernel whose `window`
does not look first maps a window that is already there. One page must
be gone, not two. Against main's `map`, which stored over the entry, it
fails (two pages gone).

**What it costs.** MEASURED, laptop, detrytus a193b20, 2026-12-27:
`make benchmark` takes 79,874,180 steps against main's 79,855,824
(0.02% more). The writers are off a trap's path, so httpbench was not
run.

**Not done here: page walks.** A hart's page walks are guaranteed to
see a store only after it runs `fence.vm` (isa.md 5.5 and 9.7), and the
kernel runs one only for a reused slot (`resume`). A thread whose walk
misses an entry another thread just mapped faults; `space::fault` then
ends the process unless the address is in the stack's reach and still
unmapped. This holds under `K` today, so it is outside B2; it is the
fault path's question before phase C.
