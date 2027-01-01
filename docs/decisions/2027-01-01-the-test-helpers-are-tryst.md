# 2027-01-01 · The tests' own programs are Tryst

After [the tests of the Rust libraries](2027-01-01-the-rust-library-tests-go.md)
went, what kept `trystd`, `trysys` and `trynum`'s floats was the small
programs that tests run to do what no tool does, and the guest side of
`make fsbench`. They are ported to Tryst, under the names they had.

**First those that use files, users, services and logs**: 25 of `tests/`
and `tools/fsbench`. Nine stay in Rust until the next pull request: those with TCP or
UDP, threads, and signal handlers that run code (`tests/*.rs`).

- `rrandom` is `tstrandom`: the `r` was for Rust.
- The users library gives the saved ids (`Cred::suid`, `Cred::sgid`),
  which two of them print and no tool needs.
- `svcterm` takes SIGHUP as a notice (`signal::notice`), since a Tryst
  program has no handler of its own. What it says is the same.
- Calls no tool makes (ignoring a signal, changing user for good, an open
  to read and write) are made by number in the program that wants one.
- `tests/test_path_independent_builds.py` and `tests/test_rust_work.py`
  built a helper as their example of a program with Rust in it. They use
  the cryptography now (`lib/tryst-crypto.rs`), which stays.
