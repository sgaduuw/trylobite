# 2026-12-03 · A failed TCP read or UDP receive takes nothing

The IP server's TCP read copied to the caller, then took the octets
from the receive buffer and acknowledged, whatever the copy did, and
only then answered. A read whose copy failed answered `E_FAULT` with
the octets gone, and a reader killed after its copy but before its
answer lost them too. It is the bug class piped had (2026-12-03, "A
failed pipe read or write takes or adds nothing"), seen while tracing
held signals, and the rule is the same: a call that reports an error
did not happen.

- **A read copies, answers, then takes.** One copy: the receive buffer
  does not wrap, since what is read is shifted out (`ip_tshift`). A
  failed copy answers `E_FAULT` and takes nothing. A copy that succeeds
  is answered, and the octets are taken and acknowledged only if the
  reply returned 0; the server is one thread, so nothing touches the
  buffer in between. The window it offers is the room `IT_RLEN` leaves,
  so it grows only by what a read took.
- **A reader killed before its answer** keeps the octets for the next
  read. No test lands a kill there: data reaches a held read only after
  a segment has gone out through the network server and come back, and
  by then the killed reader has gone and the server has its
  `NOTE_ENDED`. Checked once by hand instead, with a throwaway server
  that killed a reader (not init) itself, with `KILL_ANY`: killed before
  its copy (which then fails `E_NOPROC`), init's next read gave 0 with
  the old order and 5 with this one; killed between copy and answer
  (the reply fails), the same.
- **A UDP receive whose copy fails keeps the datagram.** A kept
  datagram's slot was freed before the copy, and one that came while a
  receive waited was dropped when the copy failed. Now the slot is
  freed only once the copy succeeds, and the waiting receive's datagram
  is kept, as if no receive had waited, after the `E_FAULT` (and so
  dropped, as any datagram, when the slots are full). UDP may
  drop datagrams, and Linux drops one whose copy faults, but keeping it
  costs a few instructions and keeps the rule. A datagram too long for
  the buffer was still `E_NOROOM` and dropped: kept, it would be the
  oldest, and so the first, for every later receive. Since 2026-12-04
  ("A failed call leaves what it would have taken") no datagram is too
  long: a receive smaller than `DATAGRAM_MAX` + 6 is `E_INVAL` when it
  arrives, and `E_NOROOM` is gone from UDP. A receiver killed
  before its answer needs nothing kept: its port and what was kept for
  it go when it ends.
- **A TCP write whose copy fails part way answers how much went in.**
  It copies into the transmit buffer as there is room, and a later
  part's copy failing answered `E_FAULT` with the earlier parts queued
  and on their way. Now it answers the count, and `E_FAULT` only when
  none went in, as a pipe write does.
- **Safe as they were**: accept and connect give the descriptor, then
  answer; one killed in between holds a descriptor that closes as it
  ends, which closes the connection, as a listener that ends resets
  what it had not accepted. A ping, `IP_ADDRESS` and `IP_NAMESERVER`
  answer words only.
- **A write with some of it in when the connection is reset or times
  out answers the count** (the owner decided, 2026-12-03, as for a pipe
  write part in when its last reader goes). It answered `E_RESET` or
  `E_TIMEDOUT`, though the other end may have had part of it. The
  connection stays dead while its descriptor is held, so the next write
  is the error at once (a read gets anything still unread first); a write with none in is the error, as
  before. The test resets the connection by ending the listener that
  had not accepted it, with the write held: init waits for the writer's
  call to be held (`ST_REPLY`) before it tells the listener to end.
