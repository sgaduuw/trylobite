# 2026-12-27 · The leaf locks (#234)

The first step of phase B of splitting the kernel lock
(docs/superpowers/specs/2026-12-26-kernel-lock-split-design.md, B1):
the leaves, the locks taken last, added while the kernel lock `K` still
holds. `PAGES` guards the free pages, `CLOCK` the time of day's offset
and the boot time, `C` the console and the log; each hart's `H`, its
time counters, became a sequence count, not a lock; `ticks` is counted
with `amoadd`. Each is taken at every
writer of what it guards, as if `K` were gone, and a build with checks
asserts in each guarded word's setter that its writer holds the lock.
`K` still makes the kernel correct: nothing here runs in parallel yet.

**One lock routine.** `ltake` and `lgive` (kernel/lock.s) take a lock's
address and rank; `K` is the first rank, the leaves the last
(`LOCK_*`, include/layout.s). Each rank is a power of 9, and in a build
with checks each hart sums the ranks it holds, so the order check of
the design's section 6 is one compare: a take while the sum is at or
above the lock's rank is out of order, and panics. Two trits a rank
keep the sum of every earlier rank below the next. A take of a lock the
hart already holds panics in every build, on the slow path only, where
it finds the word held. Every wait goes into a per-hart total that the
hart moves to `hart_lock` and the thread's `PCB_TLOCK` in its counters'
window: in `ktrap`, in `resume`, after `idle` and as a hart starts
(`ksecondary`, into no thread), and in `krelock` for the copy that gave
`K`.

**Why the order check is in checked builds only.** MEASURED, laptop,
detrytus a193b20, 2026-12-27: built always in, `make benchmark` took
4.65% more steps than main (81,964,721 against 78,321,909); behind the
`KCHECKS` constant it takes 3.69% (81,215,345). The assembler has no
conditional assembly, so `tools/kernel.py --checks` defines `KCHECKS`
with the Tryst's debug asserts. A branch on it still cost two steps a
take and a give, so each checked routine on a trap's path has two
entries, one that checks and falls into one that does the work, and
`kernel/checks.s` makes the routine's name an `.equ` of one or the
other: off, those five routines' checks cost no step (`seq_begin` and
`kconout`, off a trap's path, still branch on `KCHECKS`). The decision record of 2026-12-26 on copies
kept its hold point in every build so that the tested window is the
shipped one; the order check is different, since what it guards (that
no path takes locks out of order) is a property of the code, and the
checked suite runs every path it tests.

**`PAGES` as a reservation.** The design asked for `free_count` to be
tested and the pages taken in one `PAGES` hold. `pages::reserve(n)`
tests and takes the count in one hold; each page is then taken in a
hold of its own, cleared or copied outside it. Spawn reserves all it
needs before it claims a slot, so its hold never spans the slot's other
work, which will take locks earlier in the order once B4 lands.

**`H` a sequence count, not a lock.** Built first as a lock, `H` was
taken and given twice on every pass through the kernel by the hart that
alone writes it: about 80 of the 113 instructions this phase first
added to a getpid trap, and `K`'s holds 17 to 21% longer per request
under httpbench with the same number of holds (MEASURED, laptop, detrytus
a193b20, the hold probe on main and on the branch). Only a rare reader
on another hart ever contended it. So the hart writes its counters in a
window of a sequence count (`hart_seq`: opening adds 1 and closing 2,
so the low trit says open, and survives the word's wrap where a sign
or a parity would not), and `hartinfo` and `proc` read between two
looks at it. The floors `hart_seen` and `hart_dozed`, which readers
write so that no later look shows less, became a store-then-load
handshake: a reader that finds a stretch still open raises the floor
with `lr` and `sc` and looks again; the hart stores `hart_left` (or
`hart_woke`), opens its window (`fence w, rw`), then reads the floor.
The design's section 5.5 has the argument, with the fixes an
adversarial review of its first draft found: the wrap, the open fence,
a raise only when the stretch looks open, a look's time no earlier than
its ends, `PCB_HART` stored only inside the window, and device fences
around a hart's start and stop. Only the wrap has tests that fail
without its fix (the writer's and the reader's side, tests/
test_kernel.py); nothing in the emulator's rounds mode can show the
fences matter, so they are REASONED, and reviewed as such. A build with
checks panics if `lfold` folds into a thread not on its hart, the one
way the window's words could go torn past `proc`'s check once `K` goes.

**`C` a line at a time.** Each hart gathers what the kernel prints in a
line of its own and puts it on the console and in the log under `C` at
a newline, when `CON_LINE` code points fill it, and before the hart leaves
the kernel (`resume`, `idle`, `hart_leave`). Taking `C` around each
message would have meant some 90 call sites, and `C` held across code
that composes a message, which may take earlier locks once `K` goes.
`conout` prints its chunk under `C`, so the
console keeps `console.tst`'s promise that driver output and kernel
lines do not land in each other. A panic prints straight to the
console with no lock (`kputs_raw`), since the hart may hold `C`.
Once `K` goes two gaps open, both left for phase C: a line longer than
`CON_LINE` goes out in pieces another hart's line may land between,
and a part of a line pending as `copy_call` gives `K` prints after
what other harts print in its window.

**What it costs.** MEASURED, detrytus a193b20, 2026-12-27, on the
branch as merged. On the laptop at one hart, `make benchmark` takes
1.96% more steps than main (79,855,824 against 78,321,909), and a
getpid trap 255 instructions against main's 194: the counters' windows
in `ktrap` and `resume` with `lfold` take 38 of them, the finer locks'
takes and gives, the line's flush and `K`'s calls the rest. The windows
cost 68 before each took its hart's entry once and the checks moved
off the path (`kernel/checks.s`), and `H` as a lock 307 instructions in
all. httpbench on coruscant (16 cores, 7 rounds, against the mean of a
main run before and after), in requests a second:

| workload | harts | `H` a lock | sequence count | as merged |
|---|---|---|---|---|
| small | 1 | -4.9% | -4.9% | -3.3% |
| small | 3 | -11.7% | -9.8% | -6.8% |
| small | 6 | -15.0% | -13.4% | -10.4% |
| big4 | 1 | -1.9% | -2.6% | -1.9% |
| big4 | 3 | -5.5% | -5.9% | -3.3% |
| big4 | 6 | -5.7% | -4.6% | -3.6% |

The two main runs agree within 1.3% on small; on big4 they differed
by 5% at one hart in the last run, so its column does not separate
the versions. The design expected a step cost at one hart and
throughput flat at three and six, and said more than a few percent at
one hart would bound phase C's gain: one hart is within that, and the
loss at three and six is a longer trap under `K`, which every hart
still waits on until phase C.
