# 2027-01-01 · The tests' own programs are Tryst

After [the tests of the Rust libraries](2027-01-01-the-rust-library-tests-go.md)
went, what kept `trystd`, `trysys` and `trynum`'s floats was the small
programs that tests run to do what no tool does, and the guest side of
`make fsbench`. They are ported to Tryst, under the names they had.

**First those that use files, users, services and logs**: 25 of `tests/`
and `tools/fsbench`. **Then those with TCP or UDP and threads**: `tcpmany`,
`tcpthreads`, `tcpfill`, `tcptimeout`, `tcplimit`, `dhcpsd` and `ntpsd`.

**Two went without a port**, as they were there for the Rust library. What
they also held of the kernel, and no other test did on purpose, got a test
of its own:

- `rsig` ran the handlers of `trystd`'s `signal`, which Tryst has none of.
  The assembly programs of `tests/test_signals.py` and its neighbours hold
  the kernel's side. One break only `rsig` caught: a `sigreturn` that does
  not put `tp` back, which
  `test_tp_comes_back_after_a_handler_that_moved_it` catches now.
- `rclock` held `trystd` to giving the time in the calling thread's words
  (#186), which a Tryst program does not have: a call's answers go to an
  array of the function that makes it. It also held the kernel to answering
  in the calling thread's registers rather than the first thread's.
  `tests/tstthreadclock.tst` does that now.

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
