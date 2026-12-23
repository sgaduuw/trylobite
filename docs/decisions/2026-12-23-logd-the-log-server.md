# 2026-12-23 · logd, the log server (#333)

**Why.** Every service wrote to the console: nothing outlived a reboot,
and nothing bounded what was kept. The design is
docs/superpowers/specs/2026-12-18-log-server-design.md; this is its first
part, `sbin/logd` and `crates/trylog` with no user yet (svcd is the
second, `trystd::log` the third). In Rust, not Tryst: the Tryst library
has no threads or locks yet, and the two threads are the point of it.

**Decision.** Where building it changed the design:

- **`IO_LOGSET` takes an address.** An iocall carries two words, and the
  rules are four.
- **`LOG_DEFAULT` is -1, not 0.** 0 is an age, no limit, and a service has
  to be able to ask for that over an `/etc/logd` that sets one.
- **The console copy is a rule of the log,** and copies the lines as they
  were written: what reads a console already (detrytus-site's server)
  sees what it saw before.
- **Rotation renames first and deletes last.** Deleting `keep` first, as
  the design had it, stops at a file someone reads (`E_BUSY`). Renaming
  an open file is allowed, only replacing one is not, so with the renames
  done highest first no name is ever taken, and what cannot be deleted
  waits past `keep` for the next rotation.
- **`Received::Call` has the caller's process too,** which the kernel
  always gave (`a5`) and trystd dropped: the stamp needs it, and `from` is
  the thread.
- **`current` is opened for each batch** of lines, not kept: the writer
  then holds nothing of a log that is quiet, and there may be many.
- **How a file ends is looked at,** the first time and after a failure. A
  write ends at a block's end, so a full disk or a power cut can leave
  half a line, which the next line would be glued to.
- **Memory is asked for with some to spare.** A `push` that finds none
  ends the program, and init does not restart one that exits. So whatever
  a caller can make grow goes through `trylog::grow`, which first checks
  that 8 KiB would be left. The heap keeps what it has, so those stay
  there for the paths and lists logd and trystd make without asking.
- **After a dropped line, every later one is dropped** until the writer
  takes the queue. The gap is then in one place, and the count can stand
  where the lines are missing.

**Left out.** Compression, a reader tool and logs for users other than
root, as the design has it. A flush at power-off: init kills logd with
the rest, and up to 16 KiB of a log, the queue and the batch being
written, goes with it.

**Tests.** `cargo test` in `crates/trylog`; `tests/test_logd.py`, with
`tests/logc.rs` as the client, reads `/var/log` off the disk when the
machine has stopped. `tests/rcaller.rs` is for the caller's process.
