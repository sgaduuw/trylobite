# 2026-12-19 · Handles belong to the server's process (#342)

**Why.** `Held::of` recorded the slot of the thread that gave a handle as
the descriptor's server. A thread's end does not clear descriptors
(`thread::bury`), and a process's end clears only those naming its first
slot, so a handle given by another thread outlived it, naming a slot a
later process could reuse: calls for handles it never gave, which
`rk_desc_ended` exists to prevent. Not reachable while only a process's
first thread receives, but #234's route (the first thread passes each
call to one of its own threads) makes it so.

**Decision.** A call is held by the thread that received it; what it
gives belongs to its process. `Held::of` takes `s.space().pid() + 1`, so
the descriptor, its `PCB_REFS` and `PCB_NAMED` count, and `NOTE_CLOSED`
(the space's `PCB_CLOSED`) all name the process, and calls on the
descriptor reach its first thread. `reserved_for` is unchanged: a
reservation is still one (server process, client thread), as a client
thread has one call at a time and `pass` frees the passer's before the
next thread reserves. Unthreaded servers do not change: their space is
themselves.

**Left out.** Calls held per process (any thread receives from one
queue) stays deferred in #234. So does `NOTE_CLOSED` for a thread that
is not the first: `receive` reads the notice flags of the thread's own
record, so only the first thread hears it.

**Tests.** `tests/test_pass.py`: a server thread gets a passed call and
copies from its caller; cannot reply to a call another holds; and a
handle it gave outlives it (the last failed with `E_NOPROC` on the
descriptor before the change).
