# 2026-12-03 · A descriptor is reserved before the work it names

The signalling audit found `open` with `O_TRUNC` and no free descriptor
emptying the file, committing that, and then answering `E_MFILE`: data
lost behind an error that says nothing happened. The 2026-11-22 edge
(`O_CREAT` makes a file the same way) had the same cause: the server
learns whether the caller has a descriptor only by giving it, after
the work. Eelco approved Dax's design and reversed that edge.

- **Two calls, reserve then fill.** `SYS_RESERVE(pid)` keeps the
  caller's lowest free descriptor for the server holding its call;
  `SYS_FILL(pid, fd, handle)` puts the handle there. A server whose work
  can fail or cannot be undone reserves before the work and fills after
  its commit, last, with nothing that can fail between the fill and the
  reply. `give` is the two at once (`hand` in `desc.rs`, one path), for
  a call with nothing to undo. There is no call to give a reservation
  back: the reply does that.
- **A reservation names nothing.** Its server word stays 0, the test
  every other path makes for an open descriptor, so read, write,
  iocall, close, fdflags, spawn's copy and the server-ending sweep pass
  over it with no change; `give` and `reserve` take only a free one
  (server and handle words 0). `dup2` onto one is `E_BUSY` and changes
  nothing: a new answer for `dup2`, which Eelco approved.
- **It belongs to one held call.** The handle word holds the server
  plus 1 and the flags word the client thread, and `fill` takes only a
  match for both: another thread of the same process calling the same
  server cannot be handed it. Whatever ends the call frees what was not
  filled: the reply (`rk_sys_reply`), the server ending
  (`rk_ipc_ended`), the caller's process ending (`rk_desc_ended`; its
  record is zeroed before reuse in any case). `PCB_RESV` counts a
  thread's reservations so that the reply, on every call, makes one
  small load and walks the table only when it is not 0.
- **Rejected**: give, then take back on failure (a sibling thread can
  `dup2`, spawn or close in the window, and taking back turns another
  call's success false); give first in the server (a later commit
  failure leaves a descriptor nobody was told about); probing the table
  (racy); filling implicitly at the reply.
- **What remains**: a caller whose process ends during the call, after
  the fill or after a commit whose fill then fails `E_NOPROC`, leaves
  the change made with nobody told. Accepted: nobody is left to tell.
  Its twin on the server's side: a file server that ends after its
  commit and before its reply leaves the change on the disk, and the
  caller hears `E_NOPROC` (the kernel fails the calls of a server that
  ends), which cannot tell whether the commit came.
- **Kernel code**: the first version ran the kernel's code into the
  firmware (912 trytes were free). One routine for give, reserve and
  fill, descriptor words compared as small `i32`s and the calls entered
  straight from `CALLS` left 114 trytes free, 102 once rebased on the
  slice fix ([A slice starts when a thread is
  dispatched](2026-12-03-a-slice-starts-when-a-thread-is-dispatched.md)).
- **Cost**: on 895f975, `make benchmark` 427,073,782 steps against
  427,072,660 (+1,122, +0.0003%). On 84df2cd, after the slice fix,
  405,990,010 against 405,526,706 (+0.11%), and without tee (the measure
  of [A slice starts when a thread is
  dispatched](2026-12-03-a-slice-starts-when-a-thread-is-dispatched.md))
  279,111,969 against 278,588,893 (+0.19%). Most of that is the
  pipeline's interleaving, not work: the kernel change alone is +0.05%
  (+0.16% without tee), and taking the reply's `PCB_RESV` check out of
  it saves 0.016% without tee but costs 0.04% more with tee.

The pipe server's `PP_PIPE` and the IP server's accept and connect give
the same way and are next, on these calls (batch B of the audit); the
console's `CN_OPEN` has nothing to undo and keeps `give`.
