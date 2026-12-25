# 2026-12-25 · Programs in Tryst: `svcd` and `svctl`

`sbin/svcd` and `sbin/svctl` are Tryst. `logd` is still Rust.

**`service` in `tryst/trystd` reads a service file.** It takes the place of
`crates/trysvc`, which only these two used and is gone. A slice cannot be kept
in a collection, so it gives where a key and a value are in the text (`Span`),
and svcd keeps each file's text instead of its parts. `text` has the walks over
lines and words that both programs and the reader make.

**A notice says what it is about.** `ipc`'s `Received::Notice` had only its
number; svcd needs the process that ended. `ipc` also has svcd's calls, and
`copy_in` and `copy_out`, which check nothing of the other process's address:
the kernel does.

**An empty environment.** `Environ::empty` starts from none, so nothing of
svcd's own reaches a service. The Rust emptied its own at the start, and
put each service's in it and took it out again.

**One way to lend a descriptor.** `fd::park` was the shell's; svcd's standard
output and error wait there while a service starts with its log as both.
`users::set_groups` and `Table::groups_of` were part of `session`, which now
uses them.

**Differences from the Rust, all kept:**

- A service's name in a call is at most 60 trytes. The Rust read 240, for the
  octets of 60 characters of UTF-8; a character is one tryte here.
- A service file may hold any tryte. The Rust left out one that is not UTF-8.

Otherwise the two say the same. Both were given some 40 service files, good and
bad (modes, owners, groups, users, line ends, repeated keys, names and log
rules at their limits), every operation of `svc` with good, bad and unmapped
arguments, and some 150 `svctl` commands, as root and as a user, with svcd and
without. The only differences were in the clock and in how the lines of
programs that write at once are mixed.

`trystd`'s `log`, `users::users`, `users::groups` and `sys::copy_out` in Rust had
no other caller and are gone.

**Measured** (one hart, seed 1, clock 1,800,000,000, less the same boot with
nothing typed, or for svcd without it; its start is three services, one of them
off, with no logs):

| | Rust, trytes | Tryst | Steps of | Rust | Tryst |
| --- | ---: | ---: | --- | ---: | ---: |
| `svcd` | 40,308 | 26,646 | its start | 571,960 | 582,961 |
| `svctl` | 33,066 | 22,578 | `svctl ls all` | 319,714 | 310,112 |
| | | | `svctl start b` | 274,211 | 275,287 |
| | | | `svctl set b Y 2` | 851,753 | 856,464 |

Each takes a page less (`tests/test_program_pages.py`).
