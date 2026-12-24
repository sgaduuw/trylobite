# 2026-12-04 · A failed call leaves what it would have taken

Batch C of the signalling audit, and its item 3: four places that
answered an error, or nothing at all, after they had already consumed
what the call was for. Eelco approved each fix and the two new minimum
sizes. The rule is the one of "Answers that tell the truth": an error
means nothing happened, a success means it did.

- **`CN_WRITE` faulting part way** (consd, item 3) printed its first
  chunks (243 trytes each) and answered `E_FAULT`, so a caller that
  wrote again printed them twice. It now answers the count printed,
  and `E_FAULT` only when nothing was, as a pipe or TCP write does.
- **`NT_RECEIVE`** (netd, item 5) gave window 1 back to the device
  whatever became of the frame: too long for the buffer (`E_NOROOM`),
  a failed copy (`E_FAULT`), or a reader killed before its answer, and
  the frame was gone. A receive below `FRAME_MAX` is now `E_INVAL`
  when it arrives, so no frame is too long; a failed copy or a failed
  reply keeps the frame for the next reader, and the window goes back
  only once the reply returned 0. A kept frame clears `nt_told`, or a
  listener whose receive faulted would never be told of it again.
  Latent: ipd always asks `FRAME_MAX`.
- **`IP_RECEIVE`** (ipd, item 6) answered `E_NOROOM` and dropped a
  datagram too long for the buffer. A receive below `DATAGRAM_MAX` + 6
  (1,478) is now `E_INVAL` and takes nothing. `DATAGRAM_MAX` (1,472) is
  in include/layout.s, pinned by an `.assert` to `FRAME_MAX` less the
  Ethernet, shortest IPv4 and UDP headers; ipd's own `IPD_UMAX` went,
  trystd's `net::DATAGRAM_MAX` reads it, and `tests/dnsd.tc`, which
  asked 600, asks the minimum. `E_NOROOM` is getcwd's alone now, and
  the arms that skipped it in `sbin/dhcp.rs` and trystd's DNS lookup
  are gone. Latent: trystd always asked the full size.
- **fsd's read, lseek and readdir** (item 7) moved the open file before
  the reply: a caller killed between its copy and its answer left the
  position past trytes nobody got, and the descriptor's other holders
  skipped them. They now stage where the file goes in `Server::taken`
  (the listing's key in `Server::listed`), which `serve` applies only
  when the call is Ok and `SYS_REPLY` returned 0. A write keeps
  `Server::moved`, applied after its commit whether or not anyone hears
  the answer: its trytes are on the disk, and the next write must not
  land on them. The two are kept apart on purpose, and a test pins it.
- **Why a minimum size**: keeping a datagram too long for its receive
  would leave it the oldest, and the first for every later receive, for
  ever (the 2026-12-03 reason for dropping it); cutting it short to fit
  delivers less than the call took. Refusing a buffer that cannot hold
  the longest frame or datagram makes the case impossible, and both
  callers that exist already ask that much.
- **Tests, seen red first**: consd's partial write (243 Qs, then −12);
  netd's too-small receive and faulting receive (each `E_NOROOM` or
  `E_FAULT` with the second frame given), the listener told again
  (hung), and `FRAME_MAX` − 1 refused (held); ipd's receive of 7 and of
  `DATAGRAM_MAX` + 5 (`E_NOROOM`, the datagram gone). fsd's read
  (`test_files_unanswered.py`) stops the disk server, so the child's
  read copies out and then blocks in its access-time commit, kills the
  child, and lets the disk go on: the parent read "d" before, "a" now.
  The bet that the commit, not a load before the copy, is where the
  read blocks held, so no throwaway server was needed there. netd's
  failed reply cannot be reached by an ordinary kill, which never lands
  between its copy and reply, so its test
  (`test_a_frame_whose_reader_ends_before_its_answer_stays`, Granny's)
  runs a copy of netd that kills its first reader (`KILL_ANY`, so never
  init) right there: init then gets the first frame, and the second
  with the window given back whatever the reply returned. The same
  check was first made by hand, with main's netd giving the second
  frame too. readdir's test also checks the position a listing leaves
  now, which nothing observed.
- **Measured** (the same way as on 2026-12-02: `stack_depth` over
  `user/fsd-rust.s`, the image as `fs_end - V_USER` in `shell.s`): fsd's
  image 93,873 trytes before, 94,059 after (+186, of 108,256 in its six
  pages); its deepest stack 9,504 of 29,520 both times. `make
  benchmark` took 405,759,446 steps against 405,996,865 (−0.06%).
