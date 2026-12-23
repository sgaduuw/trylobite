# 2026-11-28 · ssh, sshd and a library of audited crypto

- **No crypto of our own.** `lib/rust/trycrypto` re-exports crates.io
  crates with audits behind them, all `no_std` with default features
  off: RustCrypto's sha2, chacha20 (`legacy`, for OpenSSH's 64-bit
  nonce), poly1305, hmac, pbkdf2, base64ct and subtle, and dalek's
  curve25519, x25519 and ed25519. Its `Cargo.lock` pins all 36
  packages, which `tools/fs.py` copies into each program that names a
  library, and the build stays reproducible with the pinned rustc and
  the cargo home remapped. compiler_builtins' IR stays out, as before.
- **One modern suite**: curve25519-sha256, ssh-ed25519,
  chacha20-poly1305@openssh.com, with OpenSSH's strict key exchange
  (sequence numbers reset at NEWKEYS, against Terrapin). No RSA, no
  NIST curves, no CBC or CTR modes, no separate MAC: less to get wrong
  and less to fit in nine blocks.
- **Size.** A program image is at most 177,141 trytes; sshd is about
  161,000 and ssh 159,000. sha2's compact backend
  (`--cfg sha2_backend_soft="compact"`, unrolled SHA-512 was 84,000
  trytes alone) and opt-level z for the crates made it fit. Most of the
  rest is curve25519's scalar code (`Scalar29::mul`, `reduce`,
  `montgomery_mul`); a cheaper 64-bit multiply in `detrytus ll` is the
  next place to win room.
- **Entropy from the host.** detrytus' entropy CSR became a uniform word
  from the host's `/dev/urandom` (detrytus#88; `run --seed N` keeps the
  old repeatable stream), and `random()`, call 63, gives 32 bits of it
  by rejection. A kernel pool that mixes it with other noise is a
  thread of its own; it can change `sys_random`'s body without
  touching the call.
- **A process per connection.** A process has nine descriptors, and a
  session with its pipes, the connection and the waiter's needs used
  them up, so sshd's listener starts `sshd -i` with the accepted
  connection as standard input (made inheritable first: ipd marks
  accepted connections not to be). For the same reason a session's
  standard output and error share one pipe. Both ends catch SIGPIPE.
- **OpenSSH's sshd gives a session no window until its program
  starts**, and sends the window adjustment before saying the shell
  started; the client takes window adjustments wherever they come.
- **root only, by key**, until the users thread brings accounts and
  passwords; the client already offers a typed password to servers that
  take one, such as the host's.
