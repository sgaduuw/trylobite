# 2026-11-30 · /etc/init starts sshd, not telnetd

A new `disk.img` started `sbin/telnetd` on port 23 and had `sbin/sshd`
commented out, so the remote login on by default sent passwords as
typed. `etc/init` now starts sshd and has telnetd commented out. sshd
takes process 9, as telnetd did, so the shell is still 10. On a disk's
first boot sshd makes its host key, `/etc/ssh/ssh_host_ed25519_key`,
in the background; the console is not held up by it.

Started at every boot, the listening sshd showed what it cost: it read
the host key only to drop it, and reading one derives the public key, a
scalar multiplication of some 6.6 million steps. On one hart that
starved the rest long enough for `ping` to time out in CI's loop-link
step. The listener now only makes the key when there is none; each
connection's `sshd -i` reads and checks it as before. sshd's work at
boot is some 21,000 instructions. CI's shell step, the disk's first
boot, gets `--max-steps 200000000` for the key (about 62 million steps
in all), and the loop-link step, already at 9.9 of its default 10
million, gets room too.
