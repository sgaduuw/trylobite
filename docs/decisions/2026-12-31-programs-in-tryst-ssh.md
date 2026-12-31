# 2026-12-31 · Programs in Tryst: `ssh`, `sshd` and `ssh-keygen`

All of `/bin` and `/sbin` is Tryst now, but for the example `rthreads`.

**The protocol is `tryst/tryssh`,** a crate of small modules (`wire`, `cipher`,
`transport`, `kex`, `channel`, `keys`, `private`, `files`), and `crates/tryssh`
is gone.

**The cryptography stays Rust:** `crates/trycrypto`, audited crates none of
which is ours. `lib/tryst-crypto.rs`, which was `lib/tryst-password.rs`, gives
one primitive a function (SHA-256, X25519, Ed25519, ChaCha20, Poly1305,
Base64, passwords), and a program is linked with those it calls. The nonces,
the order of checks and the key derivation are Tryst's. `tests/tstcrypto.tst`
holds them to the RFCs' and OpenSSH's known answers.

**A signature takes no public key.** `tst_ed25519_sign` works it out from the
seed again: given a wrong one, a signature would give the secret away.

**sshd's listener has one thread.** The Rust had a thread wait for each
connection. Here the listener waits for those that have ended when the next
client comes, never more than the four connections its port may hold. The
connection's process gets it as the descriptor `-i` names, not as its standard
input.

**No thread with a big stack.** The Rust did its work on one of 177,147
trytes. The curves are now worked out on a process's first thread, whose stack
grows. The second thread, which sends what is typed or what the program
writes, has 2,187 words. Filled with a mark and read back over
`tests/test_ssh.py`, `ssh` used 877 of them at most and `sshd` 1,289.

**Text is octets.** What is 0 to 255 goes as it is, any other character as its
UTF-8. In the Rust, `ssh HOST 'echo é'` ended ssh with a panic, and a character
past 255 left the session waiting until it timed out. A password typed at `ssh`
goes as UTF-8, whole.

**A channel's window** stops at 2^32 - 1, RFC 4254's most, however much more
the other side says it gives.

**Fixed, and wrong in the Rust too:** a host added to a `known_hosts` whose
last line had no newline spoiled that line, so that the key it pinned was
forgotten and a changed one taken. A `known_hosts` that cannot be read lets no
host in, nor does a line of it that names the host with a damaged key. A key's text with a character past an octet in it is no Base64. A
program asked for before a channel is open is refused.

`ssh-keygen -l` prints the fingerprint of a key that is no point of the curve,
which the Rust refused; no signature is one of such a key's.

**Left as in the Rust:** a client that says nothing holds its connection, so
four of them keep others out; the options of an `authorized_keys` line are
not looked at; nor are `known_hosts` lines with a marker (`@revoked`) or with
hashed names, so a host they name is a new one.

**Measured** (steps of the whole machine, one hart, with the start and
`ssh-keygen`; pages of RAM as `ps` shows them during one session with the
host's OpenSSH):

| | Rust | Tryst |
| --- | ---: | ---: |
| `ssh`, trytes | 141,840 | 135,171 |
| `sshd`, trytes | 155,248 | 151,893 |
| `ssh-keygen`, trytes | 70,370 | 57,621 |
| A key made | 9,927,117 | 9,952,006 |
| One command | 121,038,619 | 135,759,022 |
| Two commands | 221,836,107 | 250,444,195 |
| 1.1 MB to the server | 970,510,751 | 884,209,836 |
| 1.1 MB from it | 1,615,740,909 | 1,437,319,511 |
| Pages, the listening `sshd` | 24 | 13 |
| Pages, a session's `sshd` | 31 | 18 |

A connection costs some 14 million steps more, and the data itself takes some
12% fewer.

In seconds a connection to `sshd` is slower than the steps say: on the owner's
laptop signing in with OpenSSH takes 8.4 s, where the Rust took 2.2 s, and
1.4 s with detrytus's `--no-jit`. The JIT compiles 3,315 pieces of code for one
such connection, 3,120 of them in the one page that has most of the
cryptography, and 669 for the Rust. That is detrytus's to mend, not `sshd`'s.

detrytus 7565ec0 mended it (sgaduuw/detrytus#247), by asking the JIT for code
only at places that are nearly always the same from one pass to the next.
Measured 2026-12-31 on the same laptop, busy with other work, from the same tree
with only the emulator changed from 2828e87: signing in takes 1.2 to 1.4 s, where
it took 9.1 to 12.1 s, and 0.9 s with `--threads`, where it took 2.3 to 2.7 s.

**Checked with OpenSSH 10.2** on the host, both ways: keys, passwords, exit
codes, a terminal, 306,000 octets of every value but 0 there and back, three
sessions at once.
