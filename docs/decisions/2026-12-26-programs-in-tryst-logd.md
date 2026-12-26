# 2026-12-26 · Programs in Tryst: `logd`

`sbin/logd` is Tryst, the first program of the disk there with two threads. It
needed a `Vec` that says when there is no memory (detrytus,
`Vec::try_reserve`): logd drops lines and counts them on a machine that is out
of it, where a plain `push` ends the program.

**`crates/trylog` is gone.** Its parts are modules beside the server
(`lines`, `queue`, `room`, `rotate`, `rules`, `stamp`), and its host tests are
those of `sbin/logd/tests.tst`, which `make tryst-test` runs. What a log's name
and a rule's number may be was written twice, here and in svcd: both now use
`trystd::log`.

**What two threads share is a `static mut` behind a `RawLock`,** reached
through `with`, which takes the lock and gives a closure the state. Nothing
but `shared.tst` names it. `sync` has a `Condvar` as well, the Rust's: a
count that a waiter sleeps on.

**A signal that a server can hear.** `signal::notice` has a handler set a flag
and the thread's alarm for now, so that `receive` comes back with a notice even
if the signal came just before it. The Rust ran a closure in the handler; a
Tryst handler is assembly (`lib/tryst-notice.s`), as those for `less` and `tee`
are. The flag is logd's own: a static of trystd's is in every program.

**The writer's stack is 972 words.** Filled with a mark and read back over all
of `tests/test_logd.py`, 358 were used at most.

**`write_all` does not call `write_some`.** It would be 126 trytes more in
nearly every program of the disk.

**Differences from the Rust:** none are known. `tests/test_logd.py` is as it
was, but that one test waits longer. With the machine's memory taken there was
room for 108 of its 200 new logs, where the Rust had room for 62, and the
writer has a directory to make for each before it comes to the last line.

`copy_in` and `device` in the Rust trystd had no other caller and are gone.

**Measured** (one hart, clock 1,800,014,400; the ticks of both
threads in `ps`):

| | Rust | Tryst |
| --- | ---: | ---: |
| Trytes | 39,704 | 27,861 |
| Pages past its own | 2 | 1 |
| Its start | 9,598 | 18,063 |
| 200 lines, a write each | 1,336,311 | 852,718 |
| 100 lines of 79 in one write | 716,362 | 675,457 |
| 300 lines, `current` 1 KiB | 2,436,731 | 1,453,611 |
| 60 new logs, a line each | 2,010,204 | 2,060,957 |
| Full queues written at a shutdown, of 12 | 6 | 7 |
