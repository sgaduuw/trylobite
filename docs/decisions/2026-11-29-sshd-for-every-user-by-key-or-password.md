# 2026-11-29 · sshd for every user, by key or password

sshd took root alone, by key. Now any user of `/etc/passwd` signs in.

- **Passwords are login's.** sshd checks them with trycrypto::password
  against `/etc/shadow`, as login and su do; nothing new under it.
  Like `login -r`, a user with no password cannot sign in with one.
- **Root by key only**, OpenSSH's default (`PermitRootLogin
  prohibit-password`): a remote root password guess never helps.
- **No account oracle.** A name that is no user's, root's password
  and an empty hash all run PBKDF2 against a fixed hash of zeros, so
  each refusal costs about as long as a wrong password (~95M steps).
- **Per-user authorized_keys**, `%h/.ssh/authorized_keys` by default;
  `-a` takes OpenSSH's AuthorizedKeysFile tokens. The file must be the
  user's or root's and not group or world writable (StrictModes), or
  it counts for nothing and sshd says why on its standard error.
- **The connection's process becomes the user.** `sshd -i` already
  ran one process per connection, so after authentication it drops to
  the user (groups, gid, uid, all three of each) before the session
  starts: nothing the client sends after that reaches a root process.
  The listener stays root. The shell is the user's, from `/etc/passwd`,
  with USER, LOGNAME, HOME and SHELL, in their home.
- **Size.** sshd is now 176,387 trytes of the 177,141 a program may
  be: pbkdf2/hmac and the passwd reader cost ~14,700. The next change
  to sshd needs room first: a cheaper 64-bit multiply in `detrytus ll`
  (curve25519's scalar code is most of it), or a larger program limit.
