# 2026-12-31 · sshd holds to an authorized key's options

sshd passed over what stands before the key in an `authorized_keys` line, so a
key limited to one command got a shell, one past its `expiry-time` still
signed in, and one marked `cert-authority` was a key like any other.

**What an option means is OpenSSH's.** `command`, `from`, `expiry-time`, `pty`
and `no-pty`, `restrict` and `cert-authority` are held to
(`sbin/sshd/allowed.tst`). Those about what sshd does not do are known and
change nothing: forwarding, `~/.ssh/rc`, keys on a token, `tunnel`,
`principals`, and `environment`, which OpenSSH leaves off by default too. Their values
are not looked at, where OpenSSH refuses a line with a malformed one.

**A line that is not understood lets nobody in,** as with OpenSSH, and sshd says
why. Whoever wrote the option meant to keep something out.

**`from` takes addresses only.** OpenSSH matches host names only with `UseDNS`,
which is off by default, and there is no reverse lookup here. A network with
bits past its prefix is a mistake and the line is not used, or a `!` before it
would keep nobody out without a word. So are an empty entry and a space, as in
`*, !10.0.0.2`: OpenSSH takes what has a space for a pattern that matches nothing.

**`expiry-time` is in UTC,** with a `Z` or without: there are no time zones.
It is only as good as the clock: with one set to before that moment the key
signs in, as with OpenSSH.

**The key is where the grammar has it.** A line's key was the first
`ssh-ed25519` in it, wherever that was, so a key in the comment of another type's
line was let in. It is now the first field, or the second after options, whose
quotes may hold spaces. In `known_hosts` it is the word after the host names.

**The client's address comes from the listening sshd,** which gives it to the
connection's process as `-r`. Without one, a key with a `from` lets nobody in.
