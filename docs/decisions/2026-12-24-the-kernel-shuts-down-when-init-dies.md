# 2026-12-24 · The kernel shuts down when init dies

When init faulted or panicked, the rest ran on without it: nothing that
ended was started again, and once the shell exited the programs of
`/etc/init` kept the machine on for ever. Now the kernel asks every program
to end, ends those that do not, lets the servers finish and powers off with
code 97 (docs/kernel.md, When init dies). Programs save what they hold when
asked: [Programs save when told to
end](2026-12-24-programs-save-when-told-to-end.md).

**The kernel does it, not another process.** Something that watches init
would need watching too. A kernel panic, Unix's answer, would lose what
`vi` and `logd` hold, though nothing is wrong with the kernel or the disk.

**Init is not started again.** Everything init knows about its children is
in its memory, and a new one would start every server a second time.

**A server is a process of the kernel's image** (`PCB_FILE` is 0), as only
those may drive a device. A registered name does not tell: `ntpd` has one.

**Programs go in two rounds**, those init did not start first. The kernel
does not know which program is the log server, but `/etc/init` starts it,
and most of what logs to it is started by `svcd` or the shell. What `svcd`
and other programs of `/etc/init` log as they end in the second round may be
lost. Init's children keep it as their parent when it dies this way, which
is how the kernel tells the rounds apart.

**Nothing syncs, and the file server is not made read-only.** It commits
every call that changes something before it answers, so there is nothing to
write out. It only has to finish the call it is in, which is why the kernel
waits for every server to be at rest.

**A panic of init is a fault.** Init exits with the shell's code, so its
exit with 101 looked like a shell's. `brk` traps with a cause no other fault
of init has.

**Five seconds a step** is what a program or a server gets at most, so a
machine is off after 15.
