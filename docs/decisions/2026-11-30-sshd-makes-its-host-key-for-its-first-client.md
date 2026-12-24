# 2026-11-30 · sshd makes its host key for its first client

Making the host key at boot, as [/etc/init starts sshd, not
telnetd](2026-11-30-etc-init-starts-sshd-not-telnetd.md) had it, cost
some 60 million steps on a new disk's first boot, and a scripted session
(the README's first example, `detrytus run --input`, capped at 10
million steps) ran out before the shell got through it on one hart. The
listening sshd now makes the key when its first client connects, before
starting that client's `sshd -i`, so two first clients cannot make two;
the client waits for it once. Boot does no key work at all, and CI's
shell step is back to its 50 million.
