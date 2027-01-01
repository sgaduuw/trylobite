# 2027-01-01 · The tests of the Rust libraries go

No program on the disk is Rust any more
([`primes`](2026-12-31-primes-the-last-rust-program-goes.md)), so what
`trystd`, `trysys` and `trynum` do on the machine matters only to the
tests' own programs and `tools/fsbench`, but for `trystd::io::Line`, with
which the password code writes a hash's rounds (`tests/test_login.py`).
Fourteen programs tested the libraries, and are gone with their tests: `rstd`, `redges`, `renv`, `rexit`, `rfloat`, `rheap`,
`rpipe`, `rsay`, `rtime`, `rtrynum`, `rclone`, `rcclone`, `rcaller` and
`rdev`. The crates stay until nothing builds on them; their host tests
(`cargo test`) stay with them.

**What only they tested of the system moved**, to tests that fail when the
kernel, the server or the program is broken there:

- `utimes` with nanoseconds and with seconds past 32 bits, `chmod` and
  `chown` with words that are none: `tests/test_files_attributes.py`;
- `environ` of an address that is not the caller's, which leaves the
  environment there was: `tests/test_spawn.py`;
- a thread's file calls start from its process's directory:
  `tests/test_files_cwd.py`;
- an alarm set before +H27 and due past it: `tests/test_wide_time.py`;
- the `clock` call past 32 bits: `tests/test_clock.py`;
- an exit code past 32 bits as `sh` says it, a sleep past +H27 by Tryst's
  `time`, and the calendar's first and last years:
  `tests/test_trystd_tryst.py`;
- that what `/dev/random` gives differs, and that all a read of
  `/dev/zero` gives is 0: `tests/tstdev.tst`.

For the rest we found a test elsewhere, from assembly or Tryst. A review
broke the kernel and the servers in places to see that one fails. Most of
`redges` pinned numbers that Rust could cut to 32 bits on their way to the
kernel, which a Tryst word cannot be.

**`tests/refused/rsecs.rs` stays.** It tests no library: it shows that a
Rust build refuses binary floats, and the cryptography is still built
from Rust with the same flag.

**No longer tested on the machine**: `trynum`'s integers and `Float`
(their host tests remain, and `tests/test_mandel.py` holds the machine's
add, subtract, multiply and divide to the same model), and `trystd` but for what the helpers use.
