# 2026-12-24 · One `passwd` at a time

Two runs of `passwd` at once could each read `/etc/shadow`, change a line
and put the file back, and the second undid the first one's change. Now the
new file is also the lock (`trystd::shadow`): `passwd` makes it under a name
of its own, open, and renames it to `/etc/shadow.lock`. It writes it there,
and renames it over `/etc/shadow` before it closes it.
Closed first, it could be replaced by the next one's, still empty, and that
renamed: with a delay put in there, five runs left one line of the file.

**The file server already has what a lock needs.** `rename` puts no file in
the place of one that a process has open (`E_BUSY`), and it does one call at
a time. So one process at a time has its file at `/etc/shadow.lock`, and when
it ends, killed or not, the file is closed and the next `passwd` puts its own
there. Nothing has to tell an old lock from a live one, and only root can
make one, as `/etc` is root's. What is open is in the file server's memory,
so a `passwd` that outlived the server would no longer have the lock.

**Not a directory made with `mkdir`.** That fails if it is there, too, but a
`passwd` that is killed would leave it, and no password could be changed
until someone removed it.

**Not a name in the kernel** (`register`). It goes with its process as well,
but there are 9, servers have 8 of them, and anyone may register one and so
keep every password from being changed.

**A `passwd` waits up to 5 seconds** for the lock, and as long again for
those that have `/etc/shadow` open, which was an error at once before. Then
it says `cannot write /etc/shadow: busy`. It does not wait for ever, because
a user can stop their own `passwd` or `su` at any point, and it then keeps
what it has open. While it does, no password can be changed; root can end it.

**A killed `passwd` leaves at most `/etc/shadow.lock`,** root's alone to
read, until the next one; or, in the few calls before it has the lock, an
empty file with its process number in the name. Before, it left the whole
new file under its number.
