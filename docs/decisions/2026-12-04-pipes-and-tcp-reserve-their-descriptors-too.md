# 2026-12-04 · Pipes and TCP reserve their descriptors too

Batch B of the signalling audit: the pipe server and the IP server
handed descriptors over with `give` after work that a failed give left
behind, on the reserve and fill calls of "A descriptor is reserved
before the work it names". Eelco approved both, and that connect
reserves when its call arrives.

- **`PP_PIPE`** gave the read end, then failed on the write end with
  `E_MFILE` and "a1 = the read end, to close". With no descriptor free
  a1 was the caller's own w3, 0 from trystd, and trystd's `pipe()`
  closed it: a failed `pipe()` closed standard input. The server now
  reserves both ends, then takes the pipe, then fills both and replies:
  `E_MFILE` gives nothing and takes no pipe. The a1 contract and
  trystd's close-back branch are gone.
- **`IP_ACCEPT`** unqueued the connection, then gave; with no descriptor
  free it reset the connection, so the other end saw a reset nobody
  meant. It reserves first and fills before it unqueues: `E_MFILE`
  leaves the connection queued, unreset, with its data.
- **`IP_CONNECT`** gave after the handshake: with none free the
  connection was made and then reset. It reserves when the call
  arrives, after its argument checks and before the route, the port or
  the SYN, and keeps the descriptor in the connection's record
  (`IT_CFD`) until it is open. Every other end of the call frees it:
  a failed handshake's reply, the IP server ending, the caller's
  process ending. A reservation is the calling thread's, so two
  threads of a process connect at once, each with its own.
- **Rejected**: reserving for connect once it is established, the
  other choice Dax put to Eelco: `E_MFILE` would still come after the
  SYN, and the other end would see a connection open and reset.
- **What remains**: a fill fails only once the caller has been killed
  (its descriptors stay until it is buried). piped then frees the pipe (or marks its write end gone, if the
  read end was filled); ipd leaves an accept's connection queued for its
  `NOTE_ENDED` sweep, and resets a connect's. No test drives these: they
  need a kill between two system calls of one server turn.
- **try_clone**: piped's reservations last one server turn, too short
  to see; a connect to a host that never answers holds one for the
  whole wait, which made trystd's `OwnedFd::try_clone` test
  deterministic (`tests/rcclone.rs`). It knows the reserve is done by
  order, not by probing descriptor 3: the thread is `ST_REPLY` to the IP
  server, and a later call of its own to that server has been answered.
- **Tests** for "takes no pipe": more failed `pipe()` calls than there
  are pipes, with none and with one descriptor free (Granny's review:
  with the pipe taken before the reserves, every other test passed).
- **`consd`'s `CN_OPEN`** has nothing to undo and keeps `give`.
- **Cost**: `make benchmark` 405,996,865 steps against 405,720,163
  (+0.07%). All of it comes with `piped.s` (the old `piped.s` with the
  new ipd gives 405,720,070). Granny measured the direct cost: `pipe()`
  and its two closes went from 10,464 steps to 11,948, +1,484 a pipe,
  about 4,500 for the benchmark's three; reads and writes are as they
  were (8,124 and 12,132 steps a cycle). The rest is the pipeline's
  interleaving, as [A descriptor is reserved before the work it
  names](2026-12-03-a-descriptor-is-reserved-before-the-work-it-names.md)
  found for the kernel change.
