# 2027-01-01 · The tests' own programs are Tryst

After [the tests of the Rust libraries](2027-01-01-the-rust-library-tests-go.md)
went, what kept `trystd`, `trysys` and `trynum`'s floats was the small
programs that tests run to do what no tool does, and the guest side of
`make fsbench`. They are ported to Tryst, under the names they had.

**First those that use files, users, services and logs**: 25 of `tests/`
and `tools/fsbench`. **Then those with TCP or UDP and threads**: `tcpmany`,
`tcpthreads`, `tcpfill`, `tcptimeout`, `tcplimit`, `dhcpsd` and `ntpsd`.

**Two went without a port**, as they tried the Rust library rather than the
system:

- `rsig` ran the handlers of `trystd`'s `signal`, which Tryst has none of.
  The kernel's side is held by the assembly programs of
  `tests/test_signals.py` and its neighbours: of 14 breaks made in
  `tryst/kernel/signal.tst` that any test caught, they caught each, and
  `rsig` eight, none alone.
- `rclock` held `trystd` to giving the time in the calling thread's words
  (#186). A Tryst program has no such words: a call's answers go to an
  array of the function that makes it.

What the ports change:

- `rrandom` is `tstrandom`: the `r` was for Rust.
- The users library gives the saved ids (`Cred::suid`, `Cred::sgid`),
  which two of them print and no tool needs.
- `svcterm` takes SIGHUP as a notice (`signal::notice`), since a Tryst
  program has no handler of its own. What it says is the same.
- Calls no tool makes (ignoring a signal, changing user for good, an open
  to read and write) are made by number in the program that wants one.
- `tests/test_path_independent_builds.py` and `tests/test_rust_work.py`
  built a helper as their example of a program with Rust in it. They use
  the cryptography now (`lib/tryst-crypto.rs`), which stays, and for the
  lock a `.rs` program's build takes, `tests/refused/rsecs.rs`.
- `tcpthreads`' threads give back the number they were told rather than the
  text, and check the rest of it themselves. `tcptimeout` does not ask for
  a limit back, which only the Rust library kept.
