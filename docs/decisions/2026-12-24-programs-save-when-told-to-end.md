# 2026-12-24 · Programs save when told to end

Nothing saved its work when it was told to end: `vi` lost its text to a
`SIGTERM`, a `SIGHUP` or the end of its input, and init ended the programs
of `/etc/init` with `SIGKILL`, so the lines `logd` had queued went with it.
The file server has nothing of the kind to save, since each call that
changes something is on the disk before its caller hears.

This is the first half of having the kernel stop the machine in order when
init dies ([the other half](2026-12-24-the-kernel-shuts-down-when-init-dies.md)): it
can only ask programs to end if they do something with the question.

**A signal ends `vi`'s input.** Its handler closes standard input
(`signal::end_input`), so the read under way, or the next one, fails, and
the editor leaves the way it does when its input ends. A flag set by the
handler would be missed if the signal came between the look at the flag and
the read, for the library makes a call that a signal cut short again. The
descriptor's number is free afterwards, and the file that `:w` or the editor's
end writes may get it, so the handler closes it once and does nothing from
then on: closing it again emptied the user's file in the middle of a `:w`.

**The copy is beside the file**, `FILE.save`, or `FILE.save.1` and on when
there is one, never over the file itself, which the user did not ask to
write. Only its owner may read it, as the file may be `/etc/shadow`. There
is no `O_EXCL`, so two editors that end at the same moment may choose the
same name.

**`logd` ends by the signal, not by exiting.** Init starts a program again
that was killed and lets one be that exited, so a `logd` that exited after
`kill` would stay down. Its handler sets a flag and an alarm for now, which
has `receive` return. From then on it refuses opens and writes: a new open
would get the handle of an old descriptor, whose writes would go to the wrong
log. It starts no search of every log for files past their age, which can take
longer than init waits; a log that is rotated meanwhile still loses its own.
The signal may come twice, for init sends it to the group and to its leader,
so the writer lets it in itself when it ends logd.

**Init waits with naps.** `receive` would take the notice of another child's
end while init waits for this one. It gives a program 3 seconds, as svcd
gives a service, and goes on at once when nobody in the group is left.
