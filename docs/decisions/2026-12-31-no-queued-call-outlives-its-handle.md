# 2026-12-31 · no queued call outlives its handle

One thread's `read` or `write` could wait for its server while another thread
closed the descriptor. The server hears of the close before it takes the call,
as `receive` gives notices first, and may give the handle out again before then:
the call then reached the new holder's connection, file or pipe (#476).

**`receive` fails such calls as it gives the notice.** Before `NOTE_CLOSED` is
given, every call still queued on that handle by a descriptor gets `E_BADF`.
That is early enough, as a server gives the number to something else only once
told, and late enough, as no descriptor is left to make another. It holds for
every server, with nothing for any to do. The one exception is a server whose
first thread itself closes the last descriptor of its own handle: it gets no
notice, so a call of another of its threads on it stays. No server does that.

**Not at the close itself.** `close` holds the process's descriptor lock and the
server's lock there, and would need each caller's too, some of them below the
server's: it would have to give the server's up between the count and the flag,
which must change as one. `receive` already takes a caller's lock both ways.

**Not by giving the call to the server first.** A stopped process's call cannot
be taken, so those would have to fail anyway.

**Not by a number for each use of a handle.** Each server would have to keep and
check it.

A call the server has already taken is its own to answer: ipd does, as the
connection closes.
