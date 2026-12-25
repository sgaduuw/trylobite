# 2026-12-25 · Threads and a lock in trystd (#234)

The second piece of threads for the Tryst servers, after the word futex.
A Tryst program can now start threads, join them, and guard what they
share with a lock that sleeps rather than spins. No server uses them yet:
ipd's threads get their own design.

**One entry for every thread.** Tryst has no function pointers, so
`thread::tst_thread(arg, stack)` can't take the function to run. Every
thread starts at the program's root `fn thread(arg: Word) -> Word`, as
every program starts at `run`, and `arg` tells the threads apart.
`lib/tryst-thread.s` makes the call (`SYS_THREAD`, entering at a stub that
calls `prog$thread` and gives its result to `thread_exit`), and
tools/fs.py adds it only to a program that calls `tst_thread`, as it does
the other host files. This needs no change to the language. A program
with one kind of thread passes nothing much in `arg`; one with several
switches on it.

**The caller gives the stack.** The heap can't: nothing frees a block when
a thread ends, and trystd has no heap of its own to keep stacks in. A
`static mut` array, one part per thread, is what a server will use, and
what the test does. So `tst_thread` is unsafe, and says what the caller
promises.

**`sync::RawLock`** is crates/trystd's, on an `AtomicWord`: free, taken,
or taken with a thread waiting. A thread that finds it taken sleeps on the
word with `FUTEX_WAIT_WORD`, and `unlock` wakes one when a thread waits.
There is no `Mutex[T]`: Tryst shares data between threads only through
statics, so the lock guards statics the program reaches while it holds
it, and a `Mutex` would add a type without adding a check.

**The statics.** trystd had one `static mut`, block.tst's count of block
windows made, which two threads making windows at once would race on: it
is now under a `RawLock`. trysrv and octets have none. Tryst's own heap
holds a lock of its own, a spin lock rather than a futex, so threads
that allocate a lot spin while one holds it: that is detrytus's to
change, if it shows. `tst$environ` in tryst-start.s is written before
`run` and only read after.

**Tests** (tests/test_trystd_threads.py, on 1 and 3 harts). Four threads
add to a count under the lock, each add a read, a wait and a write, and
none is lost; each thread's code comes back through `join`. The test also
checks that some thread found the lock taken, on one hart as well (the
wait is long enough for a tick to land inside it), since a count without
contention passes with no lock at all. A thread that
wants the lock while the first holds it is seen asleep in the kernel
(`ST_FUTEX`), then takes it once let go. `try_lock` takes a free lock and
not a taken one, and `join` refuses the caller itself. Each test was seen
to fail against a mutant: a lock that doesn't lock (adds lost on 1 and 3
harts, and no sleep), a lock that spins instead of sleeping, an `unlock` that
wakes nobody, a stub that drops the thread's code, and a `try_lock` that
always succeeds.

Next: threads in ipd, its own design (#234).
