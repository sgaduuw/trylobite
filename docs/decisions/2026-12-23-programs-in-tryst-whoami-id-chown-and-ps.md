# 2026-12-23 · Programs in Tryst: `whoami`, `id`, `chown` and `ps`

`bin/whoami`, `bin/id`, `bin/chown` and `bin/ps` are Tryst, over
`tryst/trystd/users.tst`: a process's ids, and the names for them.

**A lookup gives a row, not a line's text.** Tryst takes no borrow as a type
argument, so there is no `Option[[Tryte]]`. A `Table` holds a file's text, and
a `Row` where a line is in it, which `field` turns into text on demand. No
line is copied, and each file is read once: the Rust `id` read /etc/group
again for each group it named, which is what its steps went on.

**An id is what the Rust takes for one:** digits, with a `+` before them or
not, to 4,294,967,295. `login`, `su` and `sshd` still read these files with
the Rust. Two differences are left:

- The Rust drops a CR at a line's end; this does not, and nor does Unix.
- **A name with a single character from U+0080 to U+00FF is no one's to the
  Rust.** It is one tryte on the disk and not UTF-8, so two such names would
  read alike there, and the line is skipped. These programs compare trytes,
  and take it as any other name.

**`ps` writes a row at a time and finds the ids once.** Written 243 trytes
at a time, a row could be cut by what others say on the console. Now only
one over 243 can, which takes a user name of some 200. Going through
/etc/passwd again for each process cost less while they all ran as root, on
its first line, and far more when they did not. Steps, with 100 users more:

| `ps` | Rust | again for each | once |
| --- | ---: | ---: | ---: |
| all root's | 736,513 | 347,131 | 527,512 |
| and 12 jobs of the last user | 935,678 | 3,238,794 | 744,483 |

With `whoami` out of Rust, two tests need another small Rust
program to build: `test_path_independent_builds.py` and
`test_rust_work.py` build `bin/rfact` where they built `bin/whoami`.

**Measured** (one hart, seed 1, clock 1,800,000,000, less the same boot
with nothing typed):

| | Rust, trytes | Tryst | Steps of | Rust | Tryst |
| --- | ---: | ---: | --- | ---: | ---: |
| `whoami` | 11,491 | 4,515 | `whoami` | 265,118 | 261,275 |
| `id` | 15,716 | 5,961 | `id` | 308,206 | 265,805 |
| | | | `id nobody` | 417,043 | 353,567 |
| `chown` | 13,906 | 5,973 | `chown nobody small` | 426,334 | 414,456 |
| | | | `chown 5:6 small` | 336,027 | 333,541 |
| `ps` | 13,253 | 5,952 | `ps` | 374,356 | 342,417 |

Each shares the process's own page now, so each takes a page less
(`tests/test_program_pages.py`).
