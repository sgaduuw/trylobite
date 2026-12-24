# 2026-12-24 · Programs in Tryst: `login`, `passwd` and `su`

The three programs that check a password are Tryst. What they share is in
`tryst/trystd`: asking at the terminal (`prompt.tst`), `/etc/shadow`
(`shadow.tst`), the hashes (`password.tst`), and becoming a user and
running their shell (`session.tst`), which `login` and `su` each had a
copy of.

**The hash stays RustCrypto's, linked in.** Tryst has no SHA-256, and
[there is no cryptography of our own](2026-11-28-logging-in.md). Eelco
chose linking the Rust over writing it in Tryst. So
`lib/tryst-password.rs` gives `trycrypto::password` to Tryst as two
`extern "C"` functions, and `tools/fs.py` (`TRYST_RUST`) translates what
those reach with `detrytus ll` and puts it before the program, only for a
program that calls them. `sshd` checks with the same code.

- **No heap and no system calls in that part.** Tryst has a heap of its
  own over the same break, and Rust's calls go through words at `tp` that
  a Tryst program does not set up. So `hash_with` writes to a buffer, and
  the salt comes from the caller. Rust that needs either cannot be linked
  in this way.
- **`lib/rust-mem.s`** is the memory routines LLVM calls, out of
  `lib/rust-start.s`, for both.
- `ssh`, `ssh-keygen` and `sshd` could reach their cryptography the same
  way. Not tried.

**A password is hashed as UTF-8.** The Rust `login` hashed a character
past ASCII, one tryte from the console, as a replacement character or as
its number. So a hash `tools/fs.py` made of `hé` opened to nothing at
the console (measured), and one that `passwd` made of it would not match
the UTF-8 `ssh` sends (from the code). Now all agree, up to
U+4CE2: past it the console gives another character. **A password with
such a character set with the old `passwd` has to be set again.**

**A user name is the trytes it is.** The Rust skipped a line of
`/etc/passwd` whose name was not UTF-8, as two such names would have read
alike. Tryst compares trytes, so such a user can log in.

**A user's own group always comes first.** The Rust kept the order of
`/etc/group` if it listed the user in their own group too, so with more
groups than the 9 there is room for, that one could be left out.

**Each `passwd` writes a file of its own,** `/etc/shadow.` and its process
number, and renames it over `/etc/shadow`. The Rust's was `/etc/shadow.new`
for all. The first port emptied that one if another run had just written it,
which with delays put in left `/etc/shadow` empty, and so no one with a
password. Two runs at once can still cost one of them its change, as with
the Rust: there is no lock. A `passwd` that is killed leaves its file, root's
alone to read, until a later one has its number; the Rust left one at most.

**Measured** (one hart, seed 1, clock 1,800,000,000; steps less the same
boot without the command):

| | Rust | Tryst |
|---|---:|---:|
| `su -c true ada`, by root | 584,033 | 526,679 |
| a login, 5 rounds | 780,701 | 719,110 |
| a login, 2,000 rounds | 48,239,294 | 48,178,303 |
| `passwd ada`, by root | 48,330,203 | 48,292,745 |
| image of `login`, trytes | 30,424 | 21,687 |
| image of `passwd` | 26,375 | 19,956 |
| image of `su` | 29,302 | 21,492 |

43 sessions gave the same output from both: options, erase keys, damaged
hashes, lines that end with a return, more groups than there is room for.
