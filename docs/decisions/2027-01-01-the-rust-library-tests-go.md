# 2027-01-01 · The tests of the Rust libraries go

No program on the disk is Rust any more
([`primes`](2026-12-31-primes-the-last-rust-program-goes.md)), so what
`trystd`, `trysys` and `trynum` do on the machine matters only to the
tests' own programs. Fourteen programs tested just that, and are gone with
their tests: `rstd`, `redges`, `renv`, `rexit`, `rfloat`, `rheap`,
`rpipe`, `rsay`, `rtime`, `rtrynum`, `rclone`, `rcclone`, `rcaller` and
`rdev`. The crates stay until nothing builds on them; their host tests
(`cargo test`) stay with them.

**What only they tested of the system moved first**, and passed before
anything was deleted:

- `utimes` with nanoseconds and with seconds past 32 bits, `chmod` and
  `chown` with words that are none: `tests/test_files_attributes.py`;
- `environ` of an address that is not the caller's: `tests/test_spawn.py`;
- an exit code past 32 bits as `sh` says it, a sleep past +H27 by Tryst's
  `time`, and the calendar's first and last years:
  `tests/test_trystd_tryst.py`;
- that what `/dev/random` gives differs: `tests/tstdev.tst`.

The rest was tested elsewhere already, from assembly or Tryst. Most of
`redges` pinned numbers that Rust could cut to 32 bits on their way to the
kernel, which a Tryst word cannot be.

**`tests/refused/rsecs.rs` stays.** It tests no library: it shows that a
Rust build refuses binary floats, and the cryptography is still built
from Rust with the same flag.

**No longer tested on the machine**: `trynum`'s integers and `Float`
(their host tests remain, and `tests/test_mandel.py` holds the machine's
floats to the same model), and `trystd` but for what the helpers use.
