# 2026-12-31 · ssh reads known_hosts as OpenSSH does

ssh passed over the lines of `known_hosts` with a marker, with a hashed name or
with a pattern, so a host they name was a new one: a revoked key was taken, and
so was a changed one of a host whose name was hashed.

**A revoked key wins.** The whole file is read before the key is judged: one on a
`@revoked` line that names the host is refused, whatever a line before or after
it says. A revoked key that is damaged is taken to be this one, as a damaged
one already was another.

**Hashed names are read, never written.** `|1|SALT|HASH` is the HMAC-SHA1 of the
name. SHA-1 comes from RustCrypto's `sha1` and `hmac`, as all cryptography here
comes from audited crates, and is for this alone. A new host is added with its
name plain, as OpenSSH does unless `HashKnownHosts` is on.

**Names are compared in lower case,** and a new host's is kept so.

**`@cert-authority` is passed over:** ssh takes no certificates.

**Pattern lists are `tryst/tryssh/patterns.tst`,** which sshd's `from` uses too.
