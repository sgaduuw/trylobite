# 2026-11-28 · Logging in

The third part of users: passwords, login, passwd and su, and telnetd
asking who is there.

- **No crypto of our own.** Eelco: "you should not roll your own
  crypto". The hash is PBKDF2-HMAC-SHA-256 from the RustCrypto crates
  (`pbkdf2`, `hmac`, `sha2`) that trycrypto, the ssh work's library,
  locks; trycrypto::password only formats it, as passlib's
  pbkdf2_sha256 does, so the host's Python hashlib makes the same
  hashes for tools/fs.py and the tests. Argon2 would be the modern
  choice, but its memory cost is the point of it and a page-poor
  ternary machine is the wrong place for it; PBKDF2 needed nothing new.
- **2,000 rounds.** Each round is two SHA-256 compressions in an
  emulated ternary machine; the rounds are stored in each hash, so a
  faster machine can raise the default without old hashes going bad.
- **/etc/shadow, mode 600.** The hashes are kept from /etc/passwd,
  which everyone reads, as on Unix; passwd and su are setuid root
  (4755, set by tools/fs.py for a fixed list) to read and write it.
- **A session in a process of its own.** A child inherits all three
  ids, the saved one too, so a login that set its effective id and
  spawned the shell would hand the shell a way back to root. At the
  console, where login stays root to ask again, it starts
  `login -s NAME`, which becomes the user for good and runs the shell;
  over telnet login does that itself, being done with the session.
- **The console stays root's shell by default.** An /etc/init line
  `login` switches it, so the tests and a new disk behave as before.
  Root has no password on a new disk, and login refuses passwordless
  users over telnet, so enabling telnetd in etc/init lets no one in
  until someone runs passwd.
