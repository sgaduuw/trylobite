# Splitting the kernel lock: design

Issue #234. Status: design only, no code. Written 2026-12-26 against
main at 9aaec5c (#433), with the idle hand-off fix (ring an idle hart in
`resume` just before `klock_give`, not from `Proc::ready`) assumed to
land first.

Revision 2, same day. The author chose fine locks everywhere and no big
lock ("Q1: all at once"), and one boot page for nine full-size kernel
stacks ("Q3"). The first revision's reader/writer route is gone.
Revision 3 folds in the author's answers to Q-A to Q-J (section 10),
the fixes from a fresh review of revision 3 (six defects in the design,
listed in section 10), and one cut: page tables go under `PAGES`, with
no lock of their own. Revision 4 (after #436 merged) folds in Q-K
and Q-L: the sleepers go under `SCHED` and the entropy pool under
`DEV`, leaving 11 locks.

Every claim is labelled. **MEASURED**: a figure from a run, with where
it was run. **TRACED**: read in the code at 9aaec5c, with the file.
**REASONED**: argued, not run and not fully traced. Nothing here was
run on coruscant.

## 1. What the measurements say

MEASURED on coruscant, 2026-12-26, `diag-hold` (5fc1096) and #433, the
httpbench probe, `--threads --device-latency none` (issue #234, last
three comments):

- The one kernel lock is held 69 to 80% of the time on `small` and 78
  to 83% on `big4` at 3 and 6 harts. At 6 harts ipd's main thread waits
  for it 27 to 29% of its time against 12 to 17% of kernel work, and all
  of the growth in its kernel time from 3 to 6 harts is waiting.
- Held time splits: `copyin` and `copyout` 18 to 27% (small) and 47 to
  55% (big4), at 19 to 77 ticks a hold; `receive`, `iocall`, `reply`,
  `futex` 5 to 15 ticks a hold each, 113 to 130 holds per small request;
  idle wake-ups 7% (3 harts) to 19 to 21% (6 harts), which the hand-off
  fix addresses.

## 2. The approach

The kernel lock `klock` (called `K` below) goes. In its place, each
piece of kernel state has one **owning lock**, named in section 3, and
every path takes the owning locks of what it writes, and of what it
reads when it needs that to hold still, in the one order of section 6.
There is no lock every path takes.

The locks (REASONED; what each guards is section 3):

| Lock | Where | Guards, in short |
|---|---|---|
| `PROC` | one word | the process tree and lifecycle: slots, parents and children, groups, threads' membership, ending, signals' dispositions, creds, shutdown |
| `NAMES` | one word | the server names |
| `DEV` | one word | drivers, armed sources and the entropy pool (Q-L) |
| `D[x]` | a word in process `x`'s record | `x`'s descriptor table |
| `F[x]` | a word in process `x`'s record | the futex waits in `x`'s address space |
| `P[x]` | a word in each record | the record's state machine and everything about its own waits, calls and notices |
| `SCHED` | one word | the run queue, the idle harts, the sleepers' list, `next_wake` and the load averages (Q-K) |
| `PAGES` | one word | the free pages, every user page table and the page fields of each record (every writer of a table entry also takes or frees pages; split per space if the probe shows it busy) |
| `H[h]` | a sequence count per hart, not a lock (5.5) | hart `h`'s time counters, and the running thread's run-time words |
| `CLOCK` | one word | the time-of-day offset |
| `C` | one word | the console and the log |

`PROC` is a lock only the cold paths take (spawn, exit, kill, wait,
thread start and end, signals, jobs, creds). It is a fine lock in the
sense that matters: no hot path (call, receive, reply, copies, read,
write, futex, the scheduler, interrupts) takes it. It stays one lock
until the hold probe shows it busy, and is split then (Q-B).

The design lands in pieces (section 7): instruments and per-hart stacks
first, then copies outside `K`, then the fine locks added **while `K` is
still held**, one subsystem a PR, then `K` dropped path by path, hottest
first. The fine locks are written as if `K` were already gone and
checked by debug assertions while it is still there. Section 7 says
which pieces must land as one change.

## 3. Kernel state, what protects it today, and its owning lock

Today every item below is protected by `K` (`kernel/lock.s`), except
where marked. Writers and readers are TRACED from `tryst/kernel/*.tst`
and `kernel/*.s` at 9aaec5c. The owning lock is REASONED.

"Racy read" means a reader that takes no lock and is correct with a
value that is a moment old. Each such reader says why.

### 3.1 Globals in `kernel/data.s`

| Data | Writers | Readers | Owning lock |
|---|---|---|---|
| `klock` | `klock_take`/`klock_give` | the same | removed at the end (section 7, phase C) |
| `ticks` | `on_timer`, every hart | `info`, the halt message | none: `amoadd`; readers racy (a count) |
| `free_head`, `free_count`, `fresh_page` | `pages::take`, `pages::free` | `spawn`, `brk`, `window`, `grow_stack`, `info`, boot report | `PAGES`. `info` racy (a count); `grow_stack`, `brk`, `window`, `spawn` test `free_count` and take pages under `PAGES` in one hold, not test then take |
| `ram_pages`, `nprog`, `procs_at`, `epochs_at`, `seen_at`, `sleep_at`, `run_at`, `log_base`, the new stack page | boot only | everywhere | none: constant after boot |
| `next_slot` | `spawn::claim`, `spawn_init` | `free_slot` | `PROC` |
| `epochs_at[slot]` | `claim` | `resume` | `PROC` and `P[slot]` to write. `resume` reads it without a lock: the slot's thread became runnable after `claim` through `P[slot]` and `SCHED`, whose release and acquire order the epoch and spawn's copied text before this hart's `fence.i` (keeps 3.4.5) |
| `seen_at[hart][slot]` | `resume`, own row | own row | none: per hart |
| `log_pos`, the log page | `kout` | `info::log` | `C` |
| `numbuf` | `kputn` | `kputn` | moves onto the kernel stack (stage A1) |
| `sleepers`, `next_wake`, `next_wakeh` | `wake_sleepers`, `sleeps_until`, `wake_at`, `stuck` | `due`, `resume`, `idle` | `SCHED`. `idle` reads the pair inside its `SCHED` hold (`sched.s`, the timer setup before `wfi`). `resume` takes no `SCHED` on every path (TRACED: `trap.s` reads the pair before the retry branch), so it reads high, low, high again until the high word holds; a stale time only makes the timer early or late by one wake, which `due` corrects |
| `sleep_at[]`, `nsleep` | `sleeps_until`, `wake_sleepers`, `unlist` | `any_sleeps` | `SCHED` |
| `run_at[]`, `run_head`, `nrun` | `enqueue`, `pick`, `unlist` | the same | `SCHED` |
| `idle_harts[]`, `nidle` | `idle`, `harts::ring` | `wake_one`, `ask_to_leave`, `leaves`, `stuck` | `SCHED` |
| `nup` | `harts::joins`, `harts::leaves` | `stuck` | `SCHED` |
| `leaving[]` | `harts::start`, `ask_to_leave`, `harts::leaves` | `pick` | `SCHED` |
| `irq_armed`, `drivers[]` | `devices::drive`, `arm`, `disarm`, `ended` | `interrupts`, `stuck`, `drives_any`, `drives` | `DEV`. `stuck` reads `irq_armed` racily under the all-idle rule (section 5.4) |
| `clock_secs`, `clock_us`, `booted` | `step_clock`, boot | `clock`, `info` | `CLOCK` |
| `load_avg[]`, `next_load`, `next_loadh` | `sample_load` | `info` | `SCHED`; `info` racy |
| `down`, `down_at`, `down_ath` | `down.tst` | `stuck`, `wake_sleepers`, `spawn`, `wait::leave` | `PROC` |
| `names` | `register`, `names::ended` | `lookup` | `NAMES` |
| `hart_started[]`, `hart_startedh[]` | `harts::start`, while the hart is stopped | `hartinfo` | inside `H[h]`'s window, opened by the starting hart (5.5) |
| `hart_user`, `hart_idle`, `hart_lock`, `hart_ran`, `hart_waits` | the hart itself | `hartinfo` | inside the hart's own `H[h]` window; readers retry (5.5) |
| `hart_left`, `hart_woke` | the hart, before any lock | `ktrap`, `idle`, `hartinfo` | none: the pre-lock handshake, ordered against the floors by the window's `fence w, rw` and the reader's `fence w, r` (5.5) |
| `hart_seen`, `hart_dozed` | readers raise them (atomic `later`); the hart resets them in its window | `ktrap`, `idle` | the floors' handshake (5.5) |
| `state_word[]` | never | `Proc::enter` | none: constant |
| the kernel stack | every path | | per hart (stage A1) |

### 3.2 Outside `kernel/data.s`

| Data | Writers | Owning lock |
|---|---|---|
| `POOL` (`kernel/rust/trykern/src/random.rs`, a `static mut`) | `rk_random_event` (`devices::interrupts`, hart 0, under the `DEV` it already holds, TRACED `devices.tst`), `rk_random_u32` (SYS_RANDOM, takes `DEV`) | `DEV` |
| The console and its lines | `kout`, `kconout` | `C` (keeps `console.tst`'s promise that driver output and kernel messages do not land in each other's lines) |
| Hart controller `HC_SEND` | `harts::ring`, any hart | `SCHED` (ringing is part of taking a hart off the idle list) |
| `HC_EVENT`, `IRQ_CLAIM`, `IRQ_COMPLETE` | hart 0 only | none: single hart by construction |
| User page tables | `space::make`, `map` (from `grow_stack`, `window`, `brk`), `devices::drive`, `space::free` | `PAGES`. Readers (`mem::user_at`) read entries without it: an entry goes only from 0 to a page while the process lives (TRACED, `space.tst`), so a non-zero entry is final. `map` stores the entry with release order after clearing the page, and the reader's use of the entry as an address is ordered after its load (isa.md 5.5, rule 7). A reader that finds 0 takes `PAGES` and grows, as today |
| User pages | the process, devices, the kernel's copies | no kernel lock: a copy holds a pin (section 5.3), the bytes race with the process's own threads as today |

TRACED: there is no other mutable kernel state. `grep static` over
`tryst/kernel` finds only `globals.tst`'s `extern static`s, and the Rust
part has only the entropy pool, `POOL`.

### 3.3 The process record (`PCB_*`, include/layout.s)

New words: `PCB_LOCK` (`P`), and in a process's own record
`PCB_DLOCK` (`D`), `PCB_FLOCK` (`F`), and
`PCB_PINNED` (section 5.3), `PCB_GONE` (5.6, Q-D), and `PCB_CALLING`,
the server's calling set: `NPROC` trytes, set by `call` and cleared by
`take`, and by `Proc::ready` from `ST_CALL` (a failed call), under
`P[server]` (Q-E). `PCB_CALL_LO` and `PCB_CALL_HI` stay, as bounds on
where `receive` walks the set: a server's only caller often sits a lap
from its last one, and a walk of all 243 trytes for it would cost some
500 steps a call (REASONED from the loop) where B4b measured 7 fewer
than main. About 83 words more a record (81 for the set, the lock
words), 243 records, four pages more of tables; B4b's set alone is 3
(243 x 243 trytes), and the suite's smallest RAM boots with it.

**The one rule for state:** `PCB_STATE` is written only by a hart
holding `P[x]`, through `Proc::enter`, which asserts it in debug
builds. A transition that also changes another record's bookkeeping
holds that record's lock too (section 6).

| Fields | Writers | Owning lock |
|---|---|---|
| `PCB_STATE`, `PCB_SINCE`, `PCB_TRUN`..`PCB_TOTHER` | `Proc::enter`, 43 call sites (TRACED: a grep for `enter(ST_`, `.ready()` and `retry_if(`, less the definition) | `P[x]` |
| Saved registers while running (`PCB_SP`..`PCB_PC`) | own hart (`ktrap`, `resume`, the system call) | none: the record is this hart's alone while `ST_RUNNING` |
| Saved `PCB_A0`..`A5` while blocked | the waker: `take`, `reply`, `ipc::ended`, `send`, futex `wake`, `interrupt`, `hand_over`, `bury`, `join_now`, `jobs::stopped`; and `thread::start`, `deliver`/`sigreturn` | `P[x]` (they are part of the wait) |
| `PCB_QUEUED` | `enqueue`, `pick`, `unlist` | `SCHED` |
| `PCB_LISTED`, `PCB_ALARM`, `PCB_ALARMH` | `sleeps_until`, `wake_sleepers`, `unlist`; `alarm`, both `bury`s | `LISTED` under `SCHED`; the alarm's time under `P[x]` (`alarm` sets it under `P[x]`, then lists it under `SCHED`; its kind, `PCB_SIGALRM`, is `P[x]`'s too, as `wake_sleepers` reads it holding `P[x]`, where `PROC` cannot be taken: B6c) |
| `PCB_PEER` | `call`, `pass` | `P[x]`, and the server's `P` as the call is queued (6.1) |
| Server side: `CALLERS`, the calling set `PCB_CALLING`, `TURN`, `SERVES`, `RETRY` | `call`, `receive`, `take`, `Proc::ready`, `retry_if` | `P[server]` |
| Notices: `PENDING`, `IRQS`, `RANG`, `CLOSED`, `SIGNALS`, `NOTES`, `NFLAGS`, `INTRS`, `NOTE_NEXT` | `rouse` and callers, `mark_held`, `take_notice` | `P[x]` |
| `PCB_INTR` | `mark_held`, `interrupted_caller` | `P[server]`, the server its call is to: the mark is about that call, `mark_held` holds `P[server]` to rouse it, and `interrupted_caller` writes it inside `receive`'s hold (a caller's own `P` would be a take below `P[server]` for every lower caller). A stale mark, its call answered or its caller gone since, costs the server one `E_NOPROC` reply |
| `PCB_MAIL`, `PCB_FULL` | `send`, `recv` | `P[receiver]` |
| `PCB_RESV`, `PCB_PINNED` | `reserve`, `fill`, `release`; the copy | `P[client]` |
| `PCB_DESCS` | `close`, `dup2`, `fdflags`, `give`, `reserve`, `fill`, `release`, `inherit`, `desc::ended`, `forget` | `D[process]` |
| `PCB_REFS`, `PCB_NAMED` (a server's handle counts) | `count`, from any process's descriptor change | `amoadd`; a live server's handle count moves to or from 0 only under `P[server]`, with its `PCB_CLOSED` flag (`put`, `unref`), as `dup2` and `inherit` copy a counted descriptor; a dead one's `forget` counts down without (B5b) |
| Address space: `PTBR`, `ROOTPG`, `MIDPG`, `LEAFPG`, `USERPG`, `IMAGE`, `HEAP`, `STACK`, `MAPPED` | `make`, `map`, `grow_stack`, `brk`, `window`, `thread::start` | `PAGES` (`thread::start` copies `PTBR` under `PROC`, from fields set before the process ran) |
| Ending: `KILLED`, `ENDING`, `HOW`, `CODE`, `TEXIT`, `THREADS` | `thread::end`, `on_kill`, `thread::exit`, `thread::start`, `bury` | `PROC`, and `P[t]` for `KILLED` (so the kill and the waking of a blocked thread are one step). Racy reads in `ktrap` and `resume`: a kill set a moment after the read is seen at the next trap, within a slice, as a kill of a thread in user mode is today |
| Signals: `SIGNOTE` | `post`, `stop`, `renote`, `take`, `jobs` | `PROC` and `P[t]`; `resume`'s read is racy as for `KILLED`. A thread going to sleep checks it under `P[t]` (5.2) |
| Signals: `SIGPEND`, `SIGMASK`, `SIGCATCH`, `SIGIGN`, `SIGENTRY` | `signal.tst` | `PROC` (`sigmask` and `sigreturn` take it: `post` reads every thread's mask). `info` reads the mask and the actions racily, a word each: what consd decides by them is old when the call returns, `PROC` or not (B6d) |
| Jobs, creds, loading: `PARENT`, `PGRP`, `CPGRP`, `CHELD`, `HELD`, `STOP`, `STOPWAIT`, `RUID`..`GROUPS`, `FILE`, `LOADER`, `LOADED`, `IMGSIZE`, `ENVP` | `jobs.tst`, `cred.tst`, `wait::leave`, spawn | `PROC`, which each call of `jobs.tst` and `cred.tst` takes, and `kill` too: the process it finds is the one it signals (B6d). `info` reads `PARENT` and `halted` racily, as it does the signal fields. `receive`'s halted test (`STOP`, `HELD`) reads racily and is rechecked when a stopped process goes on: `unpark` wakes the server, as today |
| `PCB_NAME` | `set_name`, `thread::start` | `P[x]` |
| Every word, at `claim` | `spawn::claim` clears the whole record (`spawn.tst`) | `PROC` and `P[slot]`; the clear skips `PCB_LOCK`, `PCB_DLOCK` and `PCB_FLOCK`, which a racing walker may hold or wait on, and sets the state through `enter` |
| `PCB_SPACE` | `claim` | `PROC` and `P[x]`; stable for the life of a tenant, so read without a lock by anyone holding the record alive |
| `PCB_HART`, `PCB_SLICE`, `PCB_SLICEH` | own hart (`PCB_HART` only inside `resume`'s window) | none: own; `proc` reads `PCB_HART` from other harts, inside a sequence read (5.5) |
| `PCB_CPU`, `PCB_RAN`, `PCB_TLOCK` | own hart in `ktrap`, `resume`, `krelock`; `PCB_TLOCK` also `kfold` (from `Proc::enter`, since C4a) | inside the running hart's `H[h]` window; `proc` reads them in a sequence read of that hart and checks `PCB_HART` is still it (5.5) |

### 3.4 Invariants `K` holds today, beyond mutual exclusion

TRACED unless marked. Each needs a new owner, given in section 5.

1. **Test-and-sleep is one step.** `call` tests `ST_RECEIVE` and
   `receive` enters it after finding no caller; `futex`, `recv`/`send`,
   `lookup`/`register`, `wait`/`bury`, `join`/`bury` likewise.
2. **The hart that blocks a thread reads it afterwards.** `schedule`
   (sched.s) reads `PCB_STATE(s0)` after the system call, and
   `syscall::blocks` reads `PCB_SIGNOTE` and may call
   `interrupt_sleeper` after the call has gone to sleep.
3. **An address space outlives every copy into it**: copies and frees
   both run under `K`. Since C4b the space's own calls (`brk`, `window`,
   page faults) run without it, and the space outlives them because their
   thread counts in `PCB_THREADS` until it is released (5.7).
4. **A thread in `ST_REPLY` leaves only by** its server's `reply` or
   `pass`, its server's end (`ipc::ended`), or its own process's end
   (`thread::end` readies every thread with `state < 0`).
   `interruptible` excludes `ST_REPLY`; `unpark` wakes only
   `ST_STOPPED` and `ST_CALL`.
5. **Text copied by spawn is visible to another hart's `fence.i`**
   through `K`'s release and acquire.
6. **Time counters**: each hart writes its own under `K`, `hartinfo`
   and `proc` read under `K`, with the `hart_left`/`hart_woke`
   handshake (tests/test_proc_times.py).
7. **`stuck` sees a still table** when it decides to power off or
   report a deadlock.
8. **A process cannot gain callers, names, descriptors or notices while
   it is being buried**, since burial runs under `K` in one go
   (`wait::bury`: `ipc::ended`, `names::ended`, `desc::ended`).
9. **The kernel runs on the trapped process's page table** until
   `resume` or `idle` switches it, and `release` switches to
   `PTBR_BOOT` before freeing (`kernel/syscall.s`). Nothing frees a
   space another hart has loaded, because nothing else runs.

## 4. Prerequisites

TRACED, each with what it needs.

1. **One kernel stack per hart.** `la sp, kstack_top` in seven places:
   `ktrap`, `retry`, `kpanic` (trap.s), `kentry`, `ksecondary`
   (entry.s), `abort`, `k$tryst_panic` (rt.s). The author's choice: one
   page taken at boot beside the tables (`pages::init`), nine stacks of
   2187 trytes, which is exactly one page (9 x 2187 = 19,683 = 3^9),
   reached through the direct map; `ktrap` finds this hart's from `tp`,
   which it loads from `PCB_HART` before taking any lock. `KSTACK_ROOM`
   stays 2187 a hart, and the old stack's room in the data page is free
   for data. MEASURED on this laptop (assembling `shell.s` at 9aaec5c
   with detrytus 6383 and `--listing`): the data page has about 17,800
   trytes free today, so the page at boot is needed, not optional. The
   deepest kernel call is not measured: stage A1 adds a guard word at
   the bottom of each stack, checked in debug builds.
2. **`numbuf`** (`kputn`'s scratch) onto the stack.
3. **The system call's outcome** must say what this hart does next
   without reading the thread again (3.4.2): `SCHEDULE` splits into
   `BLOCKED` (go to `pick`) and `YIELD` (`requeue`). `release` (from
   `exit`, `on_kill` and `on_fault`) ends in `pick` directly, not in
   `schedule`, which would read the state of a record already buried
   and perhaps claimed by another hart (TRACED: `syscall.s`, `j
   schedule`; `sched.s` reads `PCB_STATE(s0)`).
4. **The kernel off the user's page table** (3.4.9): once a thread can
   be woken, run and end on another hart while this one is still in the
   kernel on its table, its root page could be freed under this hart.
   `ktrap` and `retry` switch to `PTBR_BOOT` (`resume` writes the
   thread's `ptbr` before it branches to `retry`, trap.s, so a retried
   `receive` or `lookup` would otherwise run, and block, on the user's
   table; or `resume` writes `ptbr` after that branch, which is the
   smaller change) (the kernel is mapped globally, and
   every kernel access to user memory goes through the direct map,
   TRACED in `mem.tst`); `resume` switches to the next thread's, as now.
   Cost: one `csrw` a trap, and a TLB miss or two in the kernel's own
   mappings if `PTBR_BOOT`'s ASID differs (REASONED). Chosen (Q-F); A2
   measures its step cost at 1 hart.
5. **Lock waits are counted for every lock.** `klock_take` adds its wait
   to `hart_lock` and leaves it for `ktrap` to add to `PCB_TLOCK`. Every
   take of every lock counts into a per-hart running total that the hart
   folds into `hart_lock` and the running thread's `PCB_TLOCK` inside its
   own `H[h]` window (5.5). PI_LOCK and HI_LOCK are the sum of every lock's waits
   (Q-C); the hold probe breaks them down by lock.
6. **The hold probe** (`diag-hold`) updates one table with plain stores
   in `klock_give`: it needs a table per hart (summed when printed) and a
   lock index in its reason, once holds overlap.
7. **The lock routine** takes the lock's address; in debug builds it
   records the owner (hart plus 1) and the lock's rank, and asserts the
   order of section 6 (a hart taking a lock of a rank at or below the
   last one it holds panics, except two `D` or several `P` locks taken
   lowest number first). This is the only deadlock check the design has.
8. **Documentation that states the rule** changes with the code that
   breaks it: AGENTS.md "One kernel lock", `kernel/lock.s`'s header,
   trap.s's "ours while we hold the lock", docs/kernel.md Harts,
   `console.tst`, `thread.tst`'s futex paragraph, and every "under the
   kernel lock" comment (`grep -rn 'kernel lock' tryst/kernel kernel`).

## 5. How the invariants survive without `K`

REASONED unless marked.

### 5.1 Test-and-sleep (3.4.1)

Each pair's test and sleep take the same lock:

| Pair | The lock both sides take |
|---|---|
| `call` / `receive` | `P[server]` |
| `send` / `recv` | `P[receiver]` |
| futex wait / wake | `F[process]`; the waker's user store precedes its give of `F`, so a waiter that takes `F` after it sees the new value (isa.md 5.5, acquire and release) |
| `lookup` / `register` | `NAMES` |
| `wait` / `bury`, `join` / `bury` | `PROC` |
| `sleep` / `wake_sleepers` | `P[sleeper]` for the state, `SCHED` for the list; `wake_sleepers` rechecks the state under `P` |
| a hart going idle / a thread made ready | `SCHED`: the empty test, `stuck`'s verdict and the idle-list insert are one hold, and the hand-off ring reads the idle list under `SCHED`, so either the ringer sees the idle hart or the idler sees the queued thread |

### 5.2 The blocking hart lets go of the thread (3.4.2)

Once a thread's sleep is published (its `P[x]` given back), another hart
may wake it and run it. So:

- The outcome is `BLOCKED` or `YIELD` (prerequisite 3), decided before
  the publish, and `schedule` reads nothing of the thread after.
- `syscall::blocks`'s signal check moves inside the sleep: the thread
  enters its blocked state and, still holding `P[x]`, looks at
  `SIGNOTE`; `post` sets `SIGNOTE` holding `P[t]` and then, under the
  same `P[t]`, interrupts a thread that is asleep. One of the two sees
  the other (both under `P[t]`). Without K, post's busy test looks at one
  thread at a time: one it saw asleep may be ready by the time it wakes
  another, which may then give `E_INTR` with no handler run. No signal is
  lost and callers retry on `E_INTR`, so it is left so.
- After the publish this hart touches only its own stack and the next
  thread it picks, and a futex wait's give of `F`, a lock word in the
  process record that no other hart takes while it is held and `claim`
  never clears (B5c).

### 5.3 Copies, and the pin (3.4.3, 3.4.4)

`copyin` and `copyout` above a size (Q-A: set by measurement on A3's
branch, where hold time against copy size shows the locked and the
unlocked copy crossing): under the locks, find the held
call, check both ranges whole with today's `chunks(..., false)` (which
may grow a stack: `PAGES`), and set `PCB_PINNED` in the client
thread; give every lock and copy, walking the same ranges with a lookup
that never grows; take `P[client]` again and clear the pin.

While the pin is set the client's pages stay (TRACED from 3.4.4):

- Only the server thread holding the call can `reply` or `pass` it
  (`client_of` tests `PCB_PEER` against the thread), and it is copying.
- The server cannot end: `ipc::ended(p)` runs from `p`'s burial, after
  `p` has left the kernel. If its process is killed mid-copy, `p`
  finishes, unpins and goes to `on_kill` at `resume`.
- `thread::end` **skips a pinned thread** when it readies the blocked
  ones; the unpin readies it if `PCB_KILLED` is set. Until it is
  released it counts in `PCB_THREADS`, so its space is not freed.

The server's own pages stay because the server thread is a live thread
of its space. The unlocked walk reads only entries this hart found
non-zero under the locks, and entries are final (3.2).

### 5.4 `stuck` (3.4.7)

`stuck` decides "power off" or "deadlock" only when it is sure the
table is still: holding `SCHED`, the run queue is empty and every other
present hart is on the idle list. A hart leaving `wfi` takes itself off
the list under `SCHED` before it touches anything else (hart 0's
hot-plug and device work included), so while this hart holds `SCHED`
no other hart is in the kernel or in user mode and nothing can change a
state. If any other hart is awake, the answer is "wait", at once, and the
hart goes on the idle list in the same `SCHED` hold (5.1), so the last
two harts cannot each answer "wait" about the other and both sleep:
whichever takes `SCHED` second finds the other on the list. Acting
needs `PROC` (`down::idle`, `sched.tst`), which ranks before `SCHED`:
the hart gives `SCHED`, takes `PROC` then `SCHED`, and decides again
before it acts.

A hart that leaves needs one more ring (REASONED, found planning B3). Hart
A answers "wait" because hart B is awake. B is awake only to leave
(`ask_to_leave` rang it): it runs nothing and the queue stays empty.
`hart_leave` rings only while something is queued, so A is never rung, and
a machine that should power off idles instead. `hart_leave` must ring an
idle hart whatever the queue holds, so that hart decides again.

Both landed in C1a (2026-12-29), ahead of C2, where they were planned.
Until then `stuck`'s table walk stood in for the rule: under `K`, a hart
awake on another runs a record `ST_RUNNING`. C1 breaks that. A call
without `K` puts its caller in `ST_CALL` before it readies the server
(`ipc::start_call`), so for a moment no record runs while a hart is
still in the kernel, and the walk calls a deadlock that is not one.
MEASURED on a scratch probe (SYS_CALL given `K` around `on_syscall`,
the window widened): main powered off with "deadlock" before the caller
exited, at three timings; with the rule the caller finished; main with
the probe and the sleep moved past the call finished too. C1b keeps
that scenario as a test (`tests/test_ipc.py`,
`test_a_hart_held_in_a_call_is_not_taken_for_asleep`), held in
`start_call`'s window by a hold point (`call_hold`, kernel/data.s) in
place of the widened one; it fails with the rule taken out.

"Awake" is counted, not read from the hart controller: `nup`, the harts
serving the kernel, under `SCHED`, less `nidle`. Each hart counts itself:
`harts::joins` from `ksecondary`, holding `K`, and `harts::leaves` from
`hart_leave`. A hart still booting is not counted; it has no work, so a
verdict meanwhile is the one it would reach itself. Counting in
`harts::start` instead was wrong (CONFIRMED in review): the platform
removes a stopped hart at once when asked, so one asked to go between
`start`'s `HC_STATE` look and its start never runs, never leaves, and
stays counted, and the machine never powers off. A hart rung is off the list at
once (`ring`), so it counts awake until it waits again. A hart woken by
its timer or an interrupt stays on the list until it takes `SCHED`; the
first paragraph's order (off the list before anything else) holds
while `idle` takes `K` before `SCHED`, since `stuck`'s hart holds `K`
then. C2, which drops `K` from `idle`, keeps that order: `idle` takes
`SCHED` and leaves the list before anything else, hart 0's events and
device work after it (kernel/sched.s). `HC_STATE`
would be wrong too: a hart plugged in is present before it is started,
and one leaving is present, and running, until it stops.

B6d takes `PROC` for `down::idle` as above, but does not test the run
queue again once `SCHED` is back: under `K` nothing joins it in between,
so the test could not be exercised. It landed in C2 with the idle-list
rule, as a `stuck` answer that sends the hart back to `pick` (-1). It has
no test of its own (REASONED): without it the queued process waits for a
later ring, the queuer's next `pick` or the time `idle` arms for the
stage, not for good. `wake_one` alone would not do: the queuer's resume
can land in that gap, find no hart on the list, and ring nobody.

### 5.5 Time counters (3.4.6)

**Changed in B1, 2026-12-27.** `H[h]` began as a lock and is now a
sequence count. As a lock it was taken and given twice on every pass
through the kernel by its own hart. That was about 80 instructions of
about 113 B1 added to a getpid trap, and K's holds grew 17 to 21%
(MEASURED, laptop, detrytus a193b20, the hold probe on main and B1),
for a lock no one but a rare reader ever contends.

**Writers.** Only hart `h` writes its counters (`hart_user`,
`hart_idle`, `hart_lock`, `hart_ran`, `hart_waits`) and the running
thread's run-time words (`PCB_CPU`, `PCB_RAN`, `PCB_TLOCK`). It does so
in a window: it adds 1 to `hart_seq[h]`, `fence w, rw`, reads and
writes, `fence w, w`, adds 2. So the count's low trit is 0 closed and
`+` open, and as 3^27 is a multiple of 3 the classes survive the word's
wrap; a parity or a sign would not (a word's largest value is odd, and
the review of revision a98b1a4 found a closed count reading open after
the wrap, which under `K` hangs every hart). The open fence is `w, rw`,
not `w, w`, because `ktrap` and `idle` read a floor inside the window:
with `w, w` that read could take its value from before the open count,
and a reader's raise after it would be missed by the hart while passing
the reader's check. The windows are in `ktrap`, `resume`, `retry`,
`idle`, `ksecondary`, `krelock` and `kfold`; none nests, and none calls a reader.
`harts::start` opens the window of a hart it starts, which is stopped,
so it is still the only writer, with `fence i, rw` after the `HC_STATE`
read that found it stopped and `fence w, o` after the close, before the
`HC_CONTROL` that starts it; `hart_leave` puts `fence w, o` before its
stop (isa.md 5.6).

**Readers** (`hartinfo`, `proc`) read `hart_seq[h]` (retrying while
open), `fence r, r`, read, `fence r, r`, and read it again: a change
means a window overlapped, and the read starts again, with a fresh
clock. `proc` reads the thread's `PCB_HART` first and checks it again
between two `fence r, r` before the second count. `resume` stores
`PCB_HART` only inside its window, after the open count and followed by
`fence w, w` before the data: so a look that sees a move's data sees the
move, and one that sees a thread moved away and back sees the new
window's count. A store outside the window would reopen the hole (the
review of 17e2a91 found one before the window: a thread moved A, B, A
could pass a look with torn words). A count per thread would validate
the thread itself; worth it only if more of its words join the window.
Since C4a `proc` and `hartinfo` read without `K`, so a reader can meet
an open window, and spins: a window is a few instructions.

**The floors.** A reader ends a stretch still under way (user mode,
idle) at the later of its own `now` and the floor, and no later look
may show less. With no lock
between reader and hart this is a store-then-load handshake on each
side:

- the reader first reads `hart_left` (or `hart_woke`): if the stretch
  has ended it reports `later(end, floor)` and writes nothing. Only if
  it looks open does it raise the floor to `later(floor, now)` with an
  `lr`/`sc` loop (readers may race each other), `fence w, r`, and read
  `hart_left` again;
- the hart stores `hart_left` (or `hart_woke`) before any lock, opens its
  window (whose `fence w, rw` orders that store before what follows),
  then reads the floor where it ends the stretch.

Either the hart sees the raised floor or the reader sees the stretch
ended; the two cannot both miss. The cost is a bound: a reader that
found the stretch open just as the hart trapped makes the hart count up
to the reader's `now`. While `K` stands that gap includes the hart's
wait for `K`, which is why the reader raises only when the stretch looks
open (the review of a98b1a4: an unconditional raise let `PI_SYS` show
less than an earlier look). The hart resets the floor inside its window
when a stretch begins (`resume`, `idle`), so a reader whose read failed
validation and raised a floor of an earlier stretch raises it, at worst,
to a time inside the new one, which the same bound covers. An end may
pass a reader's own clock where another reader raised a floor from a
later one, so a look reports `later(now, end)` as its time (`HI_TIME`,
`PI_TIME`) rather than clamping the end. Monotonicity across looks on
different harts still assumes that clock reads follow memory order
roughly in real time, which the ISA does not state (a `csrr` is no
memory operation); every design here needs it, as `K` does today.

The checked build asserts that a window opens closed and closes open,
and that a reader on hart `h` never finds its own count open.
### 5.6 Burial (3.4.8)

`bury` runs under `PROC`. It first marks the record gone under `P[p]`
(`PCB_GONE`, a word of its own: Q-D; no state changes earlier than
today), and every way to
reach a live process (`call`, `send`, `notify`, `give`)
tests liveness under the `P` it already takes, so nothing
new arrives; then `ipc::ended`, `names::ended` and `desc::ended` walk
the table taking each record's lock in turn.

`desc::ended` must not stop at a count of names read once, as it did
(`desc.tst`, the `left` count). TRACED by the review: with `dup2` and
`close` in other processes changing `PCB_NAMED` by `amoadd` under
their own `D` only, a `dup2` in an early process raises the count
after it was read, the walk stops early, and a later process keeps a
descriptor naming the slot, which a new tenant would then receive
calls on, and an `unref` in flight, past its count's drop and before
its notice, could reach that tenant: `PCB_NAMED` drops after the
notice. This design first had the walk take every record; B5b
measured that too dear (MEASURED: a server's end that once ran in
under 200,000 steps took 496,332, and a test that fills the table
with processes failed), and has the walk re-read
`PCB_NAMED` at each record instead, which `forget` counts down, and
stop at 0. At 0 no descriptor names the server, and none can come: a
new one is a copy of one (`dup2` in its process, under that `D`,
which the walk's `forget` waits for, the copied one counted all the
while), `inherit` runs under `PROC` (serialised with `bury`), and
`give` and `fill` name the running server and test the client's gone
mark (REASONED). Each record is cleared under its own `D`; the debug
check is `PCB_NAMED == 0` after the walk.

### 5.7 Page tables and the kernel's table (3.4.9)

Prerequisite 4: the kernel never runs on a user table, so a space can be
freed while another hart is in the kernel. `space::free` runs under
`PROC` with `PAGES`, after `PCB_THREADS` is 0 and no thread of it is
pinned (asserted in debug builds).

### 5.8 Walks of the whole table

`stuck`, `sample_load`, `any_waits`, `ipc::ended`, `names::wake_lookups`,
futex `wake`, `waiter`, `leave`, `free_slot` and `interrupted_caller`
read records without holding their
locks. Rule: **a walk reads racily to find candidates and acts on each
one only under its lock, after testing it again.** A walk that only
counts (`sample_load`) is a statistic and acts on nothing. `stuck` is
the exception and has its own argument (5.4). Under the weak memory
model a racy read can see one word of a record new and another old
(state new, peer old); the test under the lock is what makes that
harmless.

## 6. Lock order

Take in this order; give in any. Never take a lock while holding one
later in the list, except as noted.

1. `PROC`
2. `NAMES`
3. `DEV`
4. `D[x]`, lowest process number first if two (in practice one at a
   time: `forget` takes and gives each in turn)
5. `F[x]`
6. `P[x]`, lowest number first when a path needs several (checked
   builds hold a hart to rising order from the last it took, while it
   holds any, which also refuses a take below one it has given since)
7. `SCHED`
8. `PAGES`
9. (`H[h]`, a sequence count since B1: no lock, 5.5)
10. `CLOCK`
11. `C`

**Out-of-order needs** are met in one of two ways, and each site says
which:

- **Collect, then act.** `wake_sleepers` collects a due sleeper
  under `SCHED`, one at a time in its own hold (since B3; `pick` and
  `requeue` call it before their own holds, `requeue` with `P[p]`
  given), gives it, and runs `down::due` (`down.tst`) only after, under
  `PROC`, which steps the stage only if its time is still up then (C2:
  two harts can find it up at once); then takes each `P[q]` and tests
  again; an alarm that sends SIGALRM does so with nothing held, and tests,
  under `PROC`, that `q`'s slot still has the epoch it found, as
  `post_held` tests only `ENDING` (found by B6d's review, landed in C2,
  `tests/test_signals.py`) (`post` takes `PROC`
  first; `post` has a second form, `post_held`, for callers already
  holding `PROC`: `bury`, `jobs::stopped` and `jobs::orphaned`, the
  shutdown's `down::start`, and `given_up` (a mask that lets fewer in,
  B6c), `killpg` and `kill` (B6d), since the order check panics on a
  second take). `pick` pops under `SCHED`, gives it, then takes `P[q]` and
  runs `q` only if it is still `ST_READY`; on an empty queue it does not
  give `SCHED` before `stuck` and the idle-list insert (5.1, 5.4) (today's `pick` already passes
  over a queued record that is not ready, `sched.tst`).
- **Try, else start again in order.** `receive` holds `P[p]` and finds
  in its own calling set (Q-E), from `TURN + 1` and wrapping, so the
  round robin `tests/test_ipc.py` pins stays, a caller `c` with a lower
  number: it tries `P[c]` once (`lr`/`sc`, no
  wait); if that fails it gives `P[p]`, takes both lowest first, and
  tests again that `c` still calls `p`.

`Proc::ready` takes `SCHED` inside the `P[x]` its caller holds and
queues; it rings no hart. The idle hand-off ring stays where the fix
puts it (Q-J), at hand-off in `resume`, which under `K` is just before
`klock_give` and afterwards is inside `resume`'s `SCHED` hold. Making ready a thread in `ST_CALL` (its call
failed) also changes its server's `CALLERS`: the caller holds both `P`
locks.

### 6.1 Each path's locks

REASONED. Hot paths first.

| Path | Locks, in order |
|---|---|
| `call(p, q)` (and `io`'s `call`) | `D[p's process]` for `io` only, then `P[p]`, `P[q]` lowest first; `SCHED` if `q` was in `ST_RECEIVE` |
| `receive(p)` | `P[p]`; then `P[c]` by try or restart; `SCHED` only to fail the calls queued on a closed handle, each under its `P[c]` (#476): the caller taken stays blocked in `ST_REPLY` |
| `reply(p, c)` | `D[c's process]` if `c` has reservations, `P[p]`, `P[c]`, `SCHED` |
| `pass(p, c, to)` | `D[c's process]` if reservations, `P` of the three lowest first, `SCHED` if `to` was receiving |
| copies | `P[p]`, `P[c]`, `PAGES` if a stack grows (either or both); none during the bytes; `P[c]` to unpin |
| `give`, `reserve`, `fill` | `D[c's process]`, then `P[c]` to test the hold, given before `put` takes `P[p's process]` (it clears `PCB_CLOSED` there, `desc.tst`): one `P` at a time (B5b) |
| `close`, `dup2`, `fdflags` | `D[own]`; `unref` then takes `P[server]` for the closed notice |
| futex wait | `PAGES` alone first, to grow the page; then `F[own]`, `P[p]`, testing without growing (Q-G, B5c) |
| futex wake | `F[own]`, each waiter's `P` in turn, `SCHED` |
| `send` / `recv` | `P[p]`, `P[q]` lowest first, `SCHED` |
| `notify`, `rouse` | `P[q]`, `SCHED` |
| `sleep`, `alarm` | `P[p]`, `SCHED` |
| timer, `requeue`, `pick`, `idle` | `P[p]` (requeue), `SCHED`; `pick` as above; the hart's own `H[h]` window for the counters |
| device interrupts (hart 0) | `DEV` (and the pool under it), `P[driver]`, `SCHED` |
| `random` | `DEV` |
| `brk`, `window`, faults that grow the stack | `PAGES` |
| `drive`, `arm` | `DEV`, `PAGES` |
| `register`, `lookup` | `NAMES`, `P[p]` (lookup's sleep), each `P[q]` to wake lookups |
| spawn, spawnw, spawnas, loadw | `PROC`, `D[parent]` (inherit), `P[child]`, `SCHED` (`claim`'s `unlist`, `spawn.tst`), `PAGES` |
| `exit`, kill, faults that end, `release`, `bury` | `PROC`, then as each step needs `NAMES`, `DEV`, `D`, `P`, `PAGES` in section 6's order; readying a thread in `ST_CALL` holds `P[t]` and `P[server]` lowest first, after `D` for `desc::release` |
| signals (`post`, `sigaction`, `sigmask`, `sigreturn`, `take`, the caught divide-by-zero fault) | `PROC`, each thread's `P`, and its server's `P` for `mark_held` (lowest first); `PAGES` when a frame's stack grows (`record`) |
| `wait`, `waitpid`, `join`, thread start and exit | `PROC`, `P` of each record changed |
| jobs, creds, `stepclock`, `environ` | `PROC`; `CLOCK` for the clock |
| `name` | `P[p]`; `PAGES` before it when the string's page is not yet there |
| `proc`, `hartinfo`, `info` | `P[x]`, then a sequence read of the running hart's `H`; a sequence read of `H[h]`; leaf counters racily or under their leaf locks |
| console output, `log` | `C` |
| hot-plug (hart 0) | `SCHED`; the started hart's `H[h]` window |
| `stuck` | `SCHED` (5.4); acts with nothing held |

## 7. How it lands

The code ends with no `K`. It can still land as reviewable PRs, in three
phases. Each PR leaves the kernel correct at 1, 3 and 6 harts.

### Phase A: what is needed whatever the locks (with `K`)

- **A1. Per-hart stacks and the instruments.** The stack page and
  `kstack_of(hart)`, guard words; `numbuf` on the stack; the lock
  routine taking an address, with owner, rank and order checks in debug
  builds; wait counting for every lock; the probe's per-hart tables.
  Behaviour unchanged (REASONED).
- **A2. Letting go of the thread.** `BLOCKED`/`YIELD`; the signal check
  inside the sleep; the kernel on `PTBR_BOOT`. Behaviour unchanged under
  `K`, each a fix for a race that exists only once `K` is gone.
- **A3. Copies outside `K`.** Section 5.3, with `K` as the lock that is
  given and taken again. The first speedup: copies are half of big4's
  held time.

### Phase B: the fine locks, added while `K` is still held

Each PR adds one subsystem's locks at **every** writer of its data, as
if `K` were gone, with debug assertions that each guarded word's writer
holds its owner. `K` still makes the kernel correct; the assertions
show coverage, and the suite runs with them on at 1 and 6 harts. No
speedup is expected from these PRs; their cost is measured (section 9).

- **B1. Leaves:** `PAGES`, `C`, `CLOCK`, `H[h]`, `ticks` by
  `amoadd`. Landed 2026-12-27, with prerequisites 5 and 7 (one lock
  routine, `ltake`/`lgive`, and every wait folded in the hart's `H`
  window). `H[h]` itself became a sequence count (5.5).
  Three choices differ from the text above: `PAGES`' one hold is a
  reservation (`pages::reserve` tests `free_count` and takes the count
  in one hold, the takes follow), so the hold never spans spawn's other
  work; `C` is held for a line, each hart gathering its own until a
  newline (kernel/console.s), not across whatever composes a message;
  and the order check is in builds with checks only (`KCHECKS`, which
  `tools/kernel.py --checks` defines, since the assembler has no
  conditional assembly; `kernel/checks.s` picks each routine's checked
  entry or the one past its checks), as Q-I said. Prerequisite 6, the hold probe's
  per-hart table, stays with the probe (`diag-hold`). See
  docs/decisions/2026-12-27-the-leaf-locks.md.
- **B2. Address spaces:** page tables under `PAGES`, the release-ordered `map`.
  Landed 2026-12-27. One entry writer, `space::put`, under `PAGES` and only
  into an entry that is 0; pages are cleared outside the lock, and a thread
  whose entry lands second gives its page back. `make`'s fields, set once
  before anything can see the process, take no lock. A walk may miss a new
  entry, which `K` never covered; closed after B2 by detrytus 0.19 (a valid
  entry reaches walks with no `fence.vm`) and `space::fault` resuming a
  fault on an entry that is valid by then. See
  docs/decisions/2026-12-27-page-tables-under-pages.md.
- **B3. The scheduler:** `SCHED`, the sleepers included; `pick`'s pop-then-lock;
  `wake_sleepers`' collect-then-act; `stuck` (5.4); `idle`'s list.
  Landed 2026-12-27. `pick` returns holding `SCHED` when the queue is empty,
  and `idle` gives it after its insert. `wake_sleepers` collects one due
  sleeper at a time and scans again after acting, so it needs no room for
  what it collects. `wake_one` keeps its unlocked first look. `stuck` runs in
  the hold but keeps its table walk: the idle-list rule moved to C2, then
  to C1a (5.4). See
  docs/decisions/2026-12-27-the-scheduler-lock.md.
- **B4. Records:** `P[x]` at all 43 state changes and every field of
  3.3 it owns, `try`-or-restart in `receive`, burial's gone mark. In
  three PRs. B4a (landed 2026-12-27): the routine, `ptake`, `pgive` and
  `ptry` (kernel/lock.s), checked builds holding a hart to four `P`s in
  rising address order; and `SCHED` one Tryst call from `ltake`, which
  measured 64 steps a call less on `receive_steps` and 0.56% on
  `make benchmark`. B4b (landed 2026-12-27): the calling set (Q-E),
  walked between the kept bounds; plain builds a few steps faster a
  call, checked ones some 100 slower for the set's asserts. B4c, in
  three: B4c-1 the word, `PCB_LOCK`, last in the record so `claim`'s
  clear leaves it, `Proc::lock`, `unlock`, `try_lock` and `held`, and
  checked builds panicking at a give of `K` while any other lock is
  held; B4c-2 `P[x]` at the 43 state changes; B4c-3 the fields and the
  gone mark. B4c-3 (2026-12-28): checked builds assert each write to a
  field `P[x]` owns in `Proc::set` and `set_tryte` (`may_write`), which
  stops their being copied into callers: a call costs some three times a
  plain one there (5,928 steps against 1,953, measured), so checked runs
  get three times the steps (`CHECKED_STEPS`, tests/kernel.py) and bounds
  of their own. Plain builds are unchanged. `PCB_GONE` is set first in
  `bury`, under `P[p]`; `call`, `send`, `notify` and `pass` test
  `reachable` under the lock they take, and `give` and `fill` get it
  through `Proc::lives`, under their own locks in B5. Every way into `Proc::ready` from `ST_CALL`
  (`signal::interrupt`, `thread::end`, `ipc::ended`) holds `P[peer]` as
  well as `P[c]`, as it unmarks the caller in the server's set.
- **B5. Descriptors, futexes, names, devices:** `D[x]`, `F[x]`,
  `NAMES`, `DEV`; the `amoadd` handle counts. In three PRs, the ranks 9^2
  to 9^5 (9 stays `PROC`'s, B6). B5a (2026-12-29): `NAMES` at
  `register`, `lookup` and `names::ended`, each copying the name in before
  the take, to keep the hold short; `lookup` tests and
  sleeps in one hold, and `LOOKUP_WHILE`'s test of the process it waits on
  is `Proc::alive`'s gone mark, set before that process's `names::ended`
  takes `NAMES`. `register` tests no gone mark, though 5.6 listed it: its caller is
  running it, so nobody is burying it. `DEV` at `drive` (`PAGES` after it),
  `arm`, `interrupts`, `devices::ended` and `random`, which moved into
  devices.tst with the pool; idle calls `interrupts` after its `SCHED` hold.
  `drives` reads its caller's own entry without `DEV`, and `stuck` reads
  `irq_armed` so (5.4). B5b (2026-12-29): `D[x]`, `PCB_DLOCK`, the
  word before `PCB_LOCK`, which `claim` leaves with it; `close`,
  `dup2`, `fdflags` and `io` (across its call) under the caller's,
  `give`, `reserve` and `fill` under the client's, through
  `lock_of`, which reads `PCB_SPACE` again under the lock; `fill`'s
  `put` inside it. `give` tests its client under `P[c]` as the
  other two do, and gives it before `put`. `reply`, `pass` and
  `ipc::ended` peek `PCB_RESV` and take the client's `D` first when it
  is not 0 (`lock_reserved`). The counts by `amoadd`
  (`word::add`). `desc::ended`'s walk as 5.6 now says. `put` counts up
  and `unref` down under the server's `P`, with the flag: a drop to 0
  made apart from its flag could follow a `give`, a close and the notice
  taken, and tell the server again of a handle it has given anew. `unref`
  notifies no server marked gone, tested under the `P` that `bury` marks
  it under, and drops `PCB_NAMED` only after the notice, so the walk, which stops at
  0, waits on its `D` (both REASONED, from the reviews). Checked
  builds assert `D` where the system calls read a table (`in_range`)
  and at every write (`Desc::set`), but writes into a free slot's
  record, which is how `inherit` fills the new child. B5c `F[x]`:
  `PCB_FLOCK`, the word before `PCB_DLOCK`, and `claim` leaves all
  three lock words. A futex wait tests and sleeps under its process's
  `F`, and a wake walks under it, re-testing each waiter under its `P`.
  The wait grows the page first with no lock held, then tests under
  `F` without growing. Q-G asked for a give-grow-restart loop; it is
  not needed, as nothing takes a page from a live process (`brk` never
  shrinks, a window stays, and nothing unmaps; TRACED in `space.tst`),
  so the second test finds what the first did. Checked builds assert
  `F` in `wake`.
- **B6. The cold paths:** `PROC` at spawn, ending, signals, wait, jobs,
  creds, shutdown. Split in four, as ending cannot be locked apart from
  the signals that end processes:
  - **B6a, `PROC` and every path that ends a process.** `wait::release`
    holds it through `thread::end`, `thread::bury` and `bury` (and all
    `bury` walks), and gives it before `down::step`, which takes it
    itself. `post` takes it, and `post_held` is for its holders;
    `take_signal` runs `take` under it, and `loadw`'s abandon tests and
    ends the child under it. `on_kill` stays without it: only `end` sets
    `KILLED`, once, under `P[t]`, and `HOW` is written before that, so
    `on_kill`, which reads `HOW` only of a process's own record, reads it
    after taking that record's `P` (REASONED). A thread marked killed
    while it runs in the kernel, then going to sleep, is readied by
    `interrupt_sleeper`, which every sleep a thread enters itself calls
    under `P[t]`, so the trap's `KILLED` test ends it; a stop's park is
    the exception, and `take` tests `ENDING` under `PROC` before it (found by B5c's review; unreachable
    under `K`). Checked builds assert `PROC` in `end`, both `bury`s,
    `leave`, `free_zombie`, `abandon` and `post_held`.
  - **B6b, `PROC` over spawn, slots and threads.** `spawn::init`,
    spawn, and spawnw and spawnas (over all of `from_windows`, so the
    parent `client_of` finds and the child are one step against
    burial) take it, as do `loadw` (whole), thread start, thread exit's
    `TEXIT` write (after `thread_ends`, which may post), `join` (its
    test and sleep against `thread::bury`) and `wait` and `waitpid`
    (moved here from B6a: the test and sleep against `bury`, and
    `STOPWAIT`). `inherit` is under `PROC` now, ordered against
    burial's descriptor walk (5.6). `claim` bumps the slot's epoch
    inside its `P[slot]` hold. Checked builds assert `PROC` in
    `free_slot`, `claim`, `spawn`, `load_part`, `join_now` and `wait`'s
    body. The `TEXIT` write has no assert of its own: it sits beside its
    take, and `release` reads it under `PROC`. `inherit`'s writes into
    the child need no `D`, as `PROC` keeps burial's walk out (5.6).
  - **B6c, `PROC` over signal state.** sigaction, sigmask and
    sigreturn take it over the whole call, as does the divide-by-zero
    fault (`ENDING`, the actions and the frame's mask); thread exit
    runs `thread_ends` inside its B6b hold. `given_up` posts with
    `post_held`, so a mask change and what it gives up are one step.
    `PCB_SIGALRM` goes to `P[x]` instead (3.3's alarm row): its one
    reader, `wake_sleepers`, holds `P[x]`, after which `PROC` cannot be
    taken, and `alarm` writes it inside its `P[x]` hold. Checked builds
    assert `PROC` in each function that writes `SIGPEND`, `SIGMASK`,
    `SIGCATCH`, `SIGIGN` or `SIGENTRY` (`forget`, `set_mask`, `deliver`,
    sigaction, both `inherit`s, `post_held`), and a source test holds
    every such write to signal.tst. Not at every write, in `may_write`
    beside `p_owns`: that was tried, and its few compares on every
    checked write made two sleep tests and a step budget fail (MEASURED;
    they pass on main and with the check removed). Those tests' margin
    is worth a look of its own.
  - **B6d, `PROC` over jobs, creds and the shutdown's idle.** Each call
    of jobs.tst (`setpgrp`, `getpgrp`, `killpg`, `group_orphaned`) and of
    cred.tst (`getcred`, `setuid`, `setgid`, `setgroups`) takes it over
    the whole call; `killpg` posts with `post_held` over its walk, so no
    member is buried, and its slot reused, between its test and its
    signal. `kill` was the same race and takes it too, and `stepclock`
    takes it to read its parent. `stuck`, shutting
    down, gives `SCHED`, takes `PROC` then `SCHED`, and calls
    `down::idle` (5.4, which says what waits for C2). Checked builds
    assert `PROC` in each call's body, in `jobs::join`, `stopped` and
    `orphaned`, `cred::inherit` and `RunAs::give`, and `down::start` and
    `idle`. `SCHED`'s writers take it beside each write, all in sched.tst,
    and a source test holds every write of `PCB_QUEUED`, `PCB_LISTED` and
    the run queue's and sleepers' words there. Asserts in `next_due` and
    `wake_at`, whose callers take it, were tried: they made the h27 sleeper
    tests fail on checked builds (MEASURED), the margin B6c found.
    `info`'s reads of the signal fields, the parent and `halted` stay
    racy (3.3).

**What must land as one change.** Each B PR must cover every writer of
the data it guards, in the same PR: a lock that some writers skip
guards nothing, and the assertions only check the writers that take it.
B4 is the large one: the 43 transitions and every reader that relies on
them are one change (TRACED count; the diff is wide but each site is
small). Phase B as a whole is reviewable in pieces but **cannot be
tested for concurrency until phase C**, because `K` still serializes
everything: until then the assertions are the only check that the
locks are taken, and nothing checks that they are enough.

### Phase C: `K` dropped, path by path

A path may stop taking `K` once every piece of state it touches has its
owning lock taken by every writer (phase B complete for that state).
After phase B, that is every path. Drop it hottest first, one PR each,
so each speedup and each new concurrency is measured and tested alone:

- **C1.** `call`, `receive`, `reply`, `read`, `write`, `iocall`, the
  copies' locked parts. C1a first, under `K`: `stuck`'s idle-list rule
  and `hart_leave`'s ring (5.4), which a call without `K` needs. C1b
  then drops `K` from the calls.

  C1b landed (2026-12-30). The calls are one table, `free_calls`
  (kernel/data.s, a flag a call by number: a walk of the calls cost
  every call that keeps `K` 57 steps), read by `ktrap` and `retry` (`kfree_call`) and by a
  checked assert in `syscall::run` that a call holds `K` exactly when it
  is not in it. `ktrap` reads the cause and the saved `a0` first and
  skips `K` for one; its time accounting needs none (5.5), and the
  killed path takes `K` before `on_kill`. `syscall.s` takes `K` after
  the call, for `resume`, `pick`, `release` and `schedule`, which stay
  `K`'s until C2; the wait is folded into the thread unless the call
  slept, when it is the hart's alone (5.2). `retry`, which comes with
  `K` from `resume`, gives it before running such a call again, after
  storing `PCB_HART` in a window of its own, as `resume` would: the
  call's waits are this hart's. `copy_call` keeps its pin and no longer
  gives `K`. An audit of the call paths for state only `K` kept safe
  found three: `receive` took a caller tested only by its unlocked walk,
  so a stop landing between the walk and the take let a stopped job's
  call be served (it now tests again under the caller's lock, whichever
  way it took it); `interrupted_caller` tested and cleared `PCB_INTR`
  under the server's lock alone, so a caller that had moved on to
  another server could lose that server's mark (now under the caller's,
  as 5.8 asks, with `PCB_INTRS` and `PCB_PENDING` cleared before a walk
  that may give the server's lock); and `procinfo::info` read another
  record's state and times without its lock, which `Proc::enter` now
  writes under it alone (now held for them).
- **C2.** The timer, `pick`, `requeue`, `idle`. With them, `resume`'s read
  of `next_wake` high, low, high (3.1), which `K` makes needless until
  then, and `idle` taking itself off the list before anything else (5.4).
  And `pick`'s `leaving`, read before its `SCHED` hold: `ask_to_leave` can
  land between that read and `idle`'s insert, find the hart not yet on the
  list and not ring it, so `leaving` is tested again inside the hold.

  C2 landed (2026-12-31). `ktrap` skips `K` for a timer trap as for a free
  call; `pick`, `requeue` and `idle` hold `SCHED` alone, and `resume` takes
  `K` only for its kill and signal exits (`krelock(0)`: the thread's
  `PCB_HART` may be another hart's yet). Hart 0 takes `K` around
  `device_irqs` alone (C3's), a call that ends holds it for `release`
  (only EXIT and TEXIT end one, and both keep it),
  and `kentry` and `ksecondary` give it before their first `pick`. Checked
  builds assert `K` held (`device_irqs`, `release`, `fault`, `on_kill`,
  `take_signal`) or not held (`pick`, `requeue`, `wake_one`). Four windows
  `K` used to close got a fix each: `idle`'s second look at `leaving`
  (above), the alarm's epoch test (section 6), `down::due`'s second look
  at the stage's time (section 6), and `stuck`'s look at the queue (5.4).
  The first three have a test each, held in its window by a hold in ticks
  (`khold_ticks`: a step of `khold` costs a different number of ticks
  with other harts busy), each RED with its fix undone; hart 0 does not
  hold in `pick`, as it takes the events that ask a hart to go.

  MEASURED 2026-12-31, httpbench on coruscant (16 cores; main fc6fb904
  run before and after, detrytus 2828e87, 7 rounds, seed 340,
  `--threads --device-latency none`): small went from 252 to 270 req/s
  at 1 hart (the control, unchanged, rose 2% in the same pass), 853 to
  951 at 3 and 814 to 1009 at 6, so 6 harts now serve more than 3; big4
  stayed at 12.3 and 21.4 at 1 and 3 harts and rose from 19.4 to 20.3
  at 6. `make benchmark` counts 0.8% fewer steps at 1 hart and 1.0%
  fewer at 3. `SCHED` busy was not measured: the hold probe predates
  phase B's locks, so section 9's C2 row is tested by throughput alone.
- **C3.** futex, `send`, `recv`, `notify`, device interrupts.

  C3 landed (2026-12-31). `free_calls` is one word a call by number, 0
  to `SYS_FUTEX`, as the free calls are no longer one range; `runs_free`
  names them apart, as `run`'s assert needs. `ktrap` skips `K` for an
  external interrupt, and hart 0's `idle` no longer takes it around
  `device_irqs`, which checked builds assert runs without it. An audit
  of the four calls found nothing only `K` kept safe (TRACED): a futex
  wait's grow already met a sibling's (`stack_to`), its test and sleep
  and the wake share `F`, `send`, `recv` and `notify` test and sleep
  under the receiver's `P` and test `reachable` under it, and a pid
  names a slot, so a send racing the slot's reuse is a send to the
  reused pid. A thread killed after `ktrap`'s look and before it sleeps
  is readied by `interrupt_sleeper` under its own lock: a test each for
  futex (between its test and its sleep, `futex_hold`) and `recv` (before
  its lock, `recv_hold`) holds it there and counts
  that the kill came that way (`killed_sleeps`). The devices: `release`
  takes `PROC` then `DEV` with no `P`, and `interrupts` takes `DEV`, the
  driver's `P` and `SCHED`, never `PROC`, and `ended` clears the driver
  under `DEV` before any page goes, so an interrupt during its driver's
  end cannot deadlock or reach a freed record (TRACED; no test, as no
  cheap counter shows the end waited in the window).

  MEASURED 2026-12-31, httpbench on coruscant (16 cores; main aac9e402
  run before and after, detrytus 2828e87, 7 rounds, seed 340,
  `--threads --device-latency none`): small went from 270 to 273 req/s
  at 1 hart, 992 to 1013 at 3 and 1022 to 1034 at 6 (the control held at
  271 to 272); big4 stayed at 12.4, 21.3 and 20.0 at 1, 3 and 6 harts.
  A hold probe (a scratch patch to `ltake` and `lgive`, two runs a row)
  timed `SCHED` and `DEV`, C2's missing figure: C3 changed neither. On
  small, `SCHED` is held 7% of the time at 3 harts and 18% at 6, a hold
  1 to 1.4 ticks on average, and `DEV` 6% and 7% at 7 ticks a hold; on
  big4, `SCHED` 6% and 9%, `DEV` under 2%. `SCHED` at 6 harts is the lock
  6 harts now queue on most, against barely more throughput than 3. `make benchmark`
  counts the same steps within 0.1% at 1 and 3 harts.
- **C4.** Everything else, and `K` itself deleted: `ktrap` and `resume`
  take no global lock, the other harts wait for init on a boot word
  instead of on `K` (`kentry`, `ksecondary`). In four PRs, as each lets
  paths that hold `K` today race each other, not only the free calls:
  C4a the time, device and info calls; C4b the address spaces (faults,
  `brk`, `window`, `thread`, `drive`, `phys`); C4c the descriptors, the
  names and a process's lifetime (`spawn`, `exit`, `wait`, `kill`,
  `give`, `fill`, `close`, `lookup`, `register`, `on_kill`, signals,
  `release`), where invariants 5 and 8 of 3.4 lose `K`; C4d `K` deleted.
  C4c goes in three: C4c1 the descriptor, name and pass calls; C4c2 the
  process's own settings (`setpgrp`, `killpg`, `setuid`, `setgid`,
  `setgroups`, `name`, `environ`, `stepclock`, `sigaction`, `sigmask`,
  `sigreturn`); C4c3 its lifetime (`spawn`, `spawnw`, `spawnas`, `loadw`,
  `exit`, `texit`, `join`, `wait`, `waitpid`, `kill`, the faults that end,
  `on_kill`, `release`, `bury`).

  MEASURED 2026-12-31, before C4a, on coruscant (main 282796d1, a hold
  probe in `ltake` and `lgive` that names `K`'s holder by call number,
  two runs a row that agree within 0.3 points): on small, `K` is held
  5.2% of the window at 1 hart, 14.2% at 3 and 17.1% at 6, beside `SCHED`'s
  1.1, 7.0 and 17.8% and `DEV`'s 2.8, 6.3 and 7.3%; on big4, `K` 2.4, 4.2
  and 4.4%. At 6 harts on small `arm` holds it 5.3% (12 to 13 ticks a
  hold), `alarm` 4.0%, `monotonic` 2.8%, `clock` 2.2%, `getcred` 0.8%,
  `fill`, `close` and `lookup` about 0.5% each; no fault took it. The
  probe's first version keyed a give by `t1` as C3's did, and in a plain
  build `pgive` is `lgive_f` with `t1` any word, so P gives were counted
  as `K`'s (`K` held 121% of a window); keyed by the lock's address
  since. The rerun gives C3's `SCHED` and `DEV` figures again.

  `puts` and `conout` print a string whole, as they promise, only under
  `K`, and only while every other printer of a line takes `K` too: a
  hart's line (`kernel/console.s`) keeps out another hart's lines up to
  `CON_LINE` code points, a longer `puts` goes out a line at a time and a
  `conout` a page at a time, each under `C`. So `putc` keeps `K` as well:
  with it free, a `putc` loop on another hart landed inside both
  (MEASURED 2026-12-31 at 3 harts, `test_a_line_longer_than_a_harts_line_prints_whole`
  and `test_a_buffer_across_two_pages_prints_whole_while_another_hart_prints`).
  No call C4a frees prints (TRACED in its review). Three printers already
  ran without `K` before it, and can land inside a long line on main too
  (REASONED; not made to happen): `harts.tst`'s "hart N joined" on the
  device path (C3), `down.tst`'s line from the timer and idle paths (C2),
  and `resume`'s `kflush`, which gives `K` before it flushes what a call
  left in the hart's line (a `putc` without its newline; 14 tries did not
  make it land). C4d holds `C` across the whole string, its pages found
  first, as `C` is the last lock, or relaxes what they promise.

  C4a landed (2026-12-31). `free_calls` runs to `SYS_CONOUT`, and
  `yield`, `getpid`, `hart`, `arm`, `log`, `info`, `proc`, `sleep`,
  `alarm`, `clock`, `gettid`, `hartinfo`, `monotonic`, `getpgrp`,
  `getcred`, `random` and `orphaned` run without `K`; `runs_free` names
  them by a `match`. `proc` takes the slot's lock before it reads what
  it shows, the signal words with the rest, and returns `E_NOPROC` for a
  slot that ended since its first look (`proc_hold`, `proc_gone`); a
  `sleep` killed before its lock is readied as C3's futex was
  (`sleep_hold`, `killed_sleeps`). Freeing `proc` made a hart wait a
  while for a record it picks, and those waits went to the next thread
  `resume` folded into, past its kernel time (`PI_LOCK` above `PI_SYS`
  in 2,982 looks in 3,000, MEASURED, plain build). So the lock waits fold
  where they happen: `kfold` (`kernel/lock.s`) from `Proc::enter`, as a
  thread leaves `ST_RUNNING`, and as `kfold(0)`, the hart's alone, in
  `pick` after it takes the record. That costs 1.4% more steps at 1 hart
  (`make benchmark` in the review, 83,197,043 against 82,071,364),
  nearly all of it `Proc::enter` no longer inlined by the compiler with
  the call in it (82,196,402 without it): the long-lived fix is the
  compiler's inline rule, not a guard here (one was tried: still 19
  calls).

  MEASURED 2026-12-31 on coruscant, the hold probe of C4's figures
  above (two runs a row): on small, `K` is held 1.2% of the window at 1
  hart, 1.7 to 1.8% at 3 and 2.1% at 6, against 5.2, 14.2 and 17.1%
  before; on big4, 0.1 to 0.2%. `arm`, `alarm`, `clock`, `monotonic` and
  `getcred` are gone from its holders, which are now `fill`, `close`,
  `lookup` and `reserve` (C4c's). `SCHED` and `DEV` did not change, and
  `SCHED` at 6 harts on small is still held 18 to 22%. httpbench (main
  23df034e before and after, detrytus 3583368a, 7 rounds, seed 340,
  `--threads --device-latency none`): small 279 to 271 req/s at 1 hart
  (the control 275 to 273), 1023 to 1012 at 3 and 1025 to 1030 at 6;
  big4 12.5 to 12.1, 21.4 to 21.7 and 19.9 to 20.3. At 1 hart small
  fell 3%, more than the control's 0.7% and the 1.4% more steps (not
  traced further); at 3 and 6 harts throughput did not move beyond the
  spread. With `K` this rarely held, what 3 and 6 harts queue on is
  `SCHED` (REASONED from the hold probe; not measured as throughput).

  C4b landed (2027-01-01). `window`, `drive`, `phys`, `brk` and
  `thread` run without `K`, and so does a load's or store's page fault
  (`space::page_fault`, the one predicate `ktrap`'s test and `fault`'s
  assert both follow); a fault that ends takes `K` in `on_fault` before
  release. Their space's page tables were already under `PAGES` (B2), and
  the space outlives them (3.4, invariant 3). What a fault decides from
  outside them, `PCB_STACK`, it no longer trusts: another thread may map
  its page and raise the stack past it after its look at the entry, so
  a page within the stack's `PCB_STACK` pages walks again (`grow_stack`'s
  true), since `raise` comes after the maps (found by the review, and
  reproduced by patching the compiled kernel). `start` copies the name under the
  process's P, since a rename may now run beside it. `start` now refuses an
  ending process (`E_NOSLOT`, `start_refused`): without `K` an end may
  come after `ktrap`'s look at `PCB_KILLED`, and a thread started then
  would run on unkilled and the process never end. The B2 races, made
  until now by patching the compiled kernel, are run as well: two threads
  grow the same pages by `window`, `brk` and the stack (`grow_hold`), one
  gives its page back (`pages_back`), and none is lost (`SI_FREE` before
  and after).

  After C4b, from its fix review (2027-01-01): `grow_stack` reads
  `PCB_STACK` under `PAGES`, since a plain load orders no later load
  (isa.md 5.5) and `mem::lookup` reloads the entry after a true
  (REASONED: the emulator did not show it). A refused reserve reads
  `PCB_STACK` again: if another thread's grow raised it, the smaller
  need is asked for again (found by the fix's own review); if not, it
  answers whether the page the caller wants is mapped now. Both are
  reproduced by patching the compiled kernel's `reserve` (the second also
  holds the other grow between its maps and its raise), and a refusal
  that asks again leaves the free count as it was. Left open: a
  grower that has reserved the last pages but not yet mapped the page
  still ends the caller; a count of growers in flight would close it.

  MEASURED 2027-01-01 on coruscant, main 80e7bd8b against the branch,
  detrytus 3583368a. The hold probe (two runs a row): `brk`, the only one
  of the five this load calls with `K`, is gone from its holders, which
  are `exit`, `close`, `lookup`, `waitpid`, `setpgrp`, `spawnas`,
  `reserve`, `fill` and `conout`; `K`, `SCHED` and `DEV` did not move
  beyond the runs' spread (`K` 0.74 to 0.76% of the window at 1 hart on
  small, 1.06 to 1.12% at 3, 1.35 to 1.40% at 6). httpbench (7 rounds,
  seed 340, `--threads --device-latency none`, main before and after):
  small 266.9 and 266.0 against 266.0 req/s at 1 hart, 995 and 969
  against 995 at 3, 1012 and 998 against 1014 at 6; big4 12.2 and 12.2
  against 12.4, 21.5 and 21.3 against 21.5, 20.2 and 19.9 against 20.1.
  The control fell 270 to 264 over the run, so coruscant was about 2%
  slower by its end; nothing here is a change in throughput.

  C4c1 landed (2027-01-01). `close`, `dup2`, `fdflags`, `give`,
  `reserve`, `fill`, `pass`, `register` and `lookup` run without `K`, and
  so do the unassigned numbers 9, 11, 12 and 14, which touch nothing
  (`E_NOCALL`). Each already took the D of the table it touches, the P of
  the client it tests and the server's P for its counts (TRACED in its
  review), and
  NAMES holds `lookup`'s test and sleep and `register`'s wake. One race
  came with freeing them: `give` tested its client under the client's P,
  gave that P, and then found the table through the client thread. Without
  `K` the client's process could end in between, and the client's slot,
  free at once as its process was ending, go to a thread of another
  process, so the handle went into that process's table, under a D it did
  not hold, and its server's count never came back to 0 (found by the
  survey before the change; reproduced by `give_hold`, with the client
  process kept unburied by a thread pinned in a long copy). It now goes
  through the process whose D `give` holds, and `Desc::may_write` lets a
  write into a free slot's record only under PROC, as `inherit`'s are. A
  `pass` whose caller's process ends between `lock_reserved` and its locks
  finds no call to pass (`pass_hold`). `test_proc_times` made harts wait
  for `K` with `fdflags`; it uses `kill` with a bad signal now, which
  keeps `K` until C4c3.

  MEASURED 2027-01-01 on coruscant, main adb537e5 against the branch,
  detrytus 3583368a. The hold probe (two runs a row): `K` is held 0.01 to
  0.02% of the window on small at 1, 3 and 6 harts, against 0.74 to
  0.76%, 1.12 to 1.16% and 1.38% on main; `close`, `lookup`, `reserve` and
  `fill` are gone from its holders, which are `exit`, `waitpid`,
  `setpgrp`, `spawnas`, `conout` and `krelock`. `SCHED` and `DEV` did not
  move beyond the runs' spread. httpbench (7 rounds, seed 340,
  `--threads --device-latency none`, main before and after): small 265.9
  and 266.7 against 267.5 req/s at 1 hart, 996 and 1007 against 998 at 3,
  1006 and 1009 against 1016 at 6; big4 11.5 and 12.3 against 11.3, 21.6
  and 21.5 against 21.5, 20.2 and 20.2 against 19.8. `K` held this rarely
  was not what limited throughput (REASONED from the hold probe).

  C4c2 landed (2027-01-01). `name`, `stepclock`, `environ`, `setpgrp`,
  `killpg`, `sigaction`, `sigmask`, `sigreturn`, `setuid`, `setgid` and
  `setgroups` run without `K`. The job, signal and credential calls take
  PROC for their whole body, and every word they touch is written under
  PROC on every other path (checked builds assert it in `kills`,
  `post_held` and the credential paths: a mutant without PROC in `killpg`
  or `set_ids` fails 46 or 72 of 493 tests); `name` writes under the thread's
  own P, and `stepclock` checks under PROC and steps under CLOCK, which
  its readers take. One race came with freeing them: `environ` stored
  `PCB_ENVP` with no lock, and `spawn` reads it twice under PROC, to
  measure the block and then to copy it. A thread's `environ` between the
  two gave the child the old block's length of the new one, a block with
  no end (reproduced with `env_hold`). It now stores the pointer under
  PROC, so the child gets the old block or the new one, whole. The block's
  trytes are still the parent's own to change between the two, as under
  `K`.

  MEASURED 2027-01-01 on coruscant, main f2f963c4 against the branch,
  detrytus 3583368a. The hold probe (two runs a row): `K` was already held
  0.010 to 0.014% of the window on small at 1, 3 and 6 harts on main, and
  is 0.008 to 0.016% on the branch, within the runs' spread; `setpgrp` is
  gone from its holders, which are `exit`, `waitpid`, `spawnas`, `conout`
  and `krelock`. httpbench (7 rounds, seed 340, `--threads
  --device-latency none`, main before and after): small 267.0 and 269.1
  against 265.1 req/s at 1 hart, 1005 and 1000 against 993 at 3, 1009 and
  992 against 1011 at 6; big4 11.2 and 12.3 against 12.3, 21.5 and 21.5
  against 21.6, 20.2 and 20.0 against 20.1. No change in throughput.

  C4c3 landed (2027-01-02). `exit`, `texit`, `spawn`, `spawnw`, `spawnas`,
  `loadw`, `wait`, `waitpid`, `join` and `kill` run without `K`, and so do
  `release`, `on_kill`, `take_signal` and every fault: `ktrap` takes `K`
  only for `putc`, `puts` and `conout` (C4d), and checked builds assert
  the rest come without it. Each already took `PROC` for its whole body
  and the `P` of each record it changes, in 6.1's order (TRACED in the
  survey). Invariant 5 (3.4) is kept by `PROC`, `P[child]` and `SCHED`,
  which order the copied text before the first `resume` of the child's
  new epoch and its `fence.i` (kernel/trap.s); invariant 8 by `PCB_GONE`
  under `P` (5.6) and by every lifetime path being `PROC`'s, as `bury`
  is. A killed trap that took `K` gives it before its ending, which runs
  without (`k_kills` counts those). One race came with freeing them: an
  exit or a fault said so before `release` took `PROC`, and a kill, or
  another thread's exit or fault, that came between decided how the
  process ended, so the console said "exited" and the parent's wait a
  kill (reproduced with `exit_hold`). `release` now says how it ended
  under `PROC`, only for the end that decided it, and says a kill there
  too, once for the process's own record, whether it came by `on_kill` or
  first of an exit or a fault. `test_proc_times` holds `K` with `puts`.
  The kernel's own lines now print without `K` too, and can land inside a
  `puts` longer than a hart's line (REASONED, as C4a's three): C4d's.

  MEASURED 2027-01-02 on coruscant, main b70f1f38 against the branch,
  detrytus 3583368a. The hold probe (two runs a row): `K` is held 0.001%
  of the window on small at 1, 3 and 6 harts, against 0.010 to 0.016% on
  main, and `conout` alone holds it; `exit`, `waitpid`, `spawnas` and
  `krelock` are gone from its holders. `SCHED` and `DEV` did not move
  beyond the runs' spread. httpbench (7 rounds, seed 340, `--threads
  --device-latency none`, main before and after): small 264.0 and 265.1
  against 265.4 req/s at 1 hart, 998 and 994 against 984 at 3, 999 and
  999 against 995 at 6; big4 12.4 and 12.1 against 12.2, 21.5 and 21.5
  against 21.4, 19.9 and 19.8 against 20.1. No change in throughput.

A path without `K` runs beside paths that still take it; that is safe
because every shared word is guarded by its owning lock in both
(REASONED: it is the definition of phase B's coverage). Path by path
is the author's choice (Q-H).

## 8. State dimensions, tests and shared predicates

### 8.1 Dimensions every phase C PR crosses

- Harts: 1, 3, 6, with `--threads`; hot-plug (a hart joining or leaving
  while others are in the kernel).
- For each pair of 5.1: the test and the sleep on two harts at once.
- A thread woken on another hart while the blocking hart is still in
  the kernel (5.2): call, receive, futex, sleep.
- Ending, which now runs beside everything else: a process killed while a thread of it
  is in `ST_CALL`, `ST_REPLY`, `ST_REPLY` pinned, `ST_RECEIVE`,
  `ST_FUTEX`, `ST_SLEEP`, `ST_READY`, running on another hart, in the
  kernel on another hart; a server ending with callers queued and held.
- A signal posted while the target is going to sleep on another hart.
- `stuck` with one hart awake, all idle, the last going idle, hart 0
  woken by a device.
- Burial racing each way in: a call, a send, a notify, a lookup, a
  `dup2` of a descriptor naming the dying server.
- Out-of-order locks: `receive` with a caller numbered below and above
  the server; `pick` popping a record made not ready since.

### 8.2 Test matrix

- The suite at 1 and 6 harts, `--threads`, with `FSD_CHECKS=1` (the
  lock assertions on) and without.
- `tests/test_ipc.py`, `tests/test_harts.py`, `tests/test_proc_times.py`
  at 6 harts.
- Per pair of 5.1, a two-process ping-pong at 6 harts run to a fixed
  count with no stall (the lost wake-up). Mutant: the test outside the
  lock must stall.
- Copies: direction x size (below the threshold, a page, many) x page
  shape (mapped, growth needed, unmapped) x the client's fate mid-copy
  (none, killed, exits from a sibling, sibling grows) x the server's fate
  (none, killed). Pairwise over the axes, plus every fate at the largest
  size and 6 harts. Each asserts the copy's result, the end reported,
  and that no page of a pinned client is freed (a debug assert in
  `space::free`); with the `thread::end` skip removed, that assert must
  fire. A debug hold point in the unlocked copy, released by the test,
  hits the window every run (Q-I: adopted, debug builds only).

  C1b brings the fates at the largest size and 6 harts
  (`tests/test_ipc.py`, `test_a_long_copy_meets_each_fate_of_client_and_server`),
  and #461 the pairwise cases over direction, size and page shape. The
  pinned-page guard is `wait::release`'s assert that a thread released is
  not pinned rather than one in `space::free`: a process's pages go only
  after its last thread is released, so a pinned client reaches the first
  before its pages reach the second. With the `thread::end` skip removed,
  it fires in each fate that ends the client mid-copy (MEASURED
  2026-12-30, checked).
- Deadlock and power-off: `msg_done`, `msg_deadlock` and shutdown at 1
  and 6 harts; mutant: `stuck` deciding with another hart awake must
  power off early.
- Lock order: every test with the order check on; a deliberate
  out-of-order take in a debug self-test must panic.

### 8.3 One function for each identifier two paths share

| Identifier | Produced by | Validated by | The one function |
|---|---|---|---|
| This hart's kernel stack | boot's stack page | `ktrap`, `retry`, panic paths | `kstack_of(hart)` |
| A system call's outcome | `syscall::run` | `kernel/syscall.s` | names in `include/layout.s` |
| "p holds c's call" | `take` | `client_of`, `give`, `reserve`, `fill`, `pass`, pin asserts | `holds(p, c)` |
| "c's call waits for q" | `call`, `pass` | `receive`, `ended`, `unpark`, `Proc::ready` | `mark_calling(q, c)`, `unmark_calling(q, c)`, `calling(q, c)`: the calling set's only access |
| A pin | the copy | `thread::end`, `space::free`'s assert | `pin`, `unpin`, `pinned` |
| "x is alive and can be reached" | `claim`, burial's gone mark | `call`, `send`, `notify`, `give` | `Proc::lives`, tested under the lock the caller holds |
| A lock's rank | section 6 | the order check | names in `include/layout.s` |
| Lock waits | every take | `PCB_TLOCK`, `hart_lock`, `ps -o lock`, `top` | one `count_wait` |

## 9. Measuring each PR

Run on coruscant by the author; nothing here was run there.

- `tools/httpbench.py`, `small` (8 clients, 10 s) and `big4` (4
  clients, 5 s), `--threads --harts N --device-latency none`, N = 1, 3,
  6, seed 340, 7 rounds, passes main, branch, main again, plus the
  unchanged detrytus control build (#422's method).
- The hold probe on the branch: per lock, holds, ticks held, mean and
  longest hold, ticks waited, and lock busy (the share of the window
  some hart holds it), for `K` while it exists, `P` of ipd, netd and
  the httpd workers, `SCHED`, `DEV`, `PAGES`, `PROC`.
- `ps -o pid,name,time,sys,lock` for ipd's main thread, netd and the
  httpd workers; `top`'s `lk` in a separate run.
- One hart: `make benchmark`'s step count (deterministic) before and
  after, and httpbench at 1 hart.

| PR | Expect (REASONED) | Falsified by |
|---|---|---|
| A1 | no change beyond the passes' spread | a throughput change; a guard word overwritten |
| A2 | throughput flat; a small step cost at 1 hart from the page-table switch at every trap (`make benchmark` steps, Q-F) | a step cost large enough to show in httpbench at 1 hart |
| A3 | copies' held ticks fall to their checks and unpin; big4 at 6 harts no longer below 3 harts | copy held ticks not falling |
| B1 to B6 | throughput flat at 3 and 6 harts (`K` still the limit); a step cost at 1 hart, since each request now takes several locks where it took one | more than a few percent at 1 hart, which would also bound phase C's gain |
| C1 | ipd's PI_LOCK at 6 harts falls well below 27 to 29%; `P[ipd]` busy becomes ipd's ceiling | `K` still busy above half: a hot path still takes it |
| C2 | idle and pick holds leave `K`; `SCHED` busy measured; idle holds per request at 6 harts no higher than with the hand-off fix under `K` (Q-J) | `SCHED` busy near `K`'s old figure: the run queue is the new single lock |
| C3, C4 | the rest; `K` gone; `DEV` busy small (Q-L) | `DEV` busy enough to delay interrupts: split the pool off again |

## 10. Decisions

The author's answers, 2026-12-26, with where each lands.

| Question | Answer | Where |
|---|---|---|
| Q1: reader/writer `K`, or fine locks everywhere | fine locks everywhere, no `K` | the whole design |
| Q3: where the per-hart stacks live | one page at boot, nine full-size stacks | prerequisite 1, A1 |
| Q-A: when a copy runs without locks | measure for the best fit | 5.3; A3 measures hold time against size |
| Q-B: one lock for the cold paths or several | one now, split when needed | section 2, `PROC` |
| Q-C: what `ps -o lock` and `top`'s `lk` count | the sum of every lock's waits | prerequisite 5 |
| Q-D: how a process being buried says "gone" | a mark of its own, `PCB_GONE` | 3.3, 5.6 |
| Q-E: how `receive` finds its callers | the calling set in the server's record | 3.3, 6, 8.3 |
| Q-F: the boot page table at every trap | yes; measure the step cost at 1 hart in A2 | prerequisite 4, section 9 |
| Q-G: may a futex wait grow the stack | no: it grows the page first, with no lock held, then tests under `F` without growing; no live process loses a page, so no start-again loop (B5c) | 6.1 |
| Q-H: drop `K` path by path or in one switch | path by path | phase C |
| Q-I: a test-only hold point in the unlocked copy | yes, debug builds only | 8.2 |
| Q-J: where the idle hand-off wake-up goes | keep the fix's placement, under `SCHED`; measure idle holds at 6 harts in C2 | section 9 |
| Q-K: the sleepers' list under its own lock or `SCHED` | one lock, `SCHED`; split again if the lock-wait probe shows `SCHED` busy | sections 2, 3.1, 5.1, 6 |
| Q-L: the entropy pool under its own lock or `DEV` | `DEV`; split again if the probe shows `DEV` busy | sections 2, 3.2, 6 |

### Fixed after a fresh review of revision 3

Each was found against the code (CONFIRMED by the reviewer unless
marked) and is fixed where named:

1. Burial's descriptor walk stopped early on a count other processes
   change: it now walks every process (5.6).
2. A hart could test the run queue empty, give `SCHED`, and go idle
   after a waker had already looked for an idle hart, losing the wake;
   and the last two harts could each judge the other awake and both
   sleep (REASONED). The empty test, `stuck`'s verdict and the idle-list
   insert are now one `SCHED` hold (5.1, 5.4, 6).
3. `claim` clears the whole record, lock words included: the clear
   skips them (3.3).
4. `release` ends in `schedule`, which reads a record that may already
   be buried and claimed: it goes to `pick` (prerequisite 3).
5. The retry path runs on the user's table, past `ktrap`'s switch
   (prerequisite 4).
6. `give` and `fill` change the server's process record too (6.1).

Smaller ones fixed with them: `post` gets a form for callers already
holding `PROC`; `wake_sleepers` runs the shutdown step after giving
the sleepers' lock (now `SCHED`, Q-K); the ending row follows section 6's order; two `D` locks follow the
lowest-first rule; the calling set is also cleared by a failed call;
the idle ring's place now matches Q-J's answer everywhere.

### What Q-K and Q-L cost

MEASURED 2026-12-26, the hold probe on coruscant: `alarm` was 1.7 to
3.4% of lock-held time (ipd re-arms after nearly every event), and
`sleep` and `random` made 0 calls.

REASONED from that: the sleepers add a little to `SCHED`'s hold time,
mostly ipd's `alarm`, and C2's row in section 9 watches `SCHED` busy,
where a split would show first. The pool's cost under `DEV` is not
nothing: a `random` call that reseeds runs five SHA-256 blocks, some
100,000 steps (TRACED, `random.rs`), and hart 0's interrupts, `drive`
and `arm` wait behind it. With 0 calls in the run measured that is
rare, but a workload that calls `random` often would show it; C3's row
watches `DEV` busy.

New questions from phase B's measurements go here.

## 11. Risks

**The riskiest: phase B's locks are untested until phase C turns them
on, and then all of them go live in the hot paths together.** With the
reader/writer route each stage made a few paths concurrent; here the
first path to drop `K` (C1) runs concurrently against every other path
that writes the state it touches, whatever phase B added. The debug
assertions show that each lock is taken; they cannot show the locks are
the right ones or that a racy read is benign. Mitigations, in order:
the per-word owner assertions in phase B (coverage); the lock-order
check (deadlock); C1 to C4 one at a time (Q-H); the 8.1 dimensions as
tests at 6 harts before each C PR merges; and a fresh review of each C
PR against section 3's tables, which each PR updates.

**Second: the memory model.** The racy reads (5.8), the release-ordered
`map` (3.2), the lock routine and the futex hand-over are argued from
detrytus's weak model (isa.md 5.5), but isa.md allows an emulator that
runs harts with no store buffering, and if `--threads` on coruscant's
x86 host gives total store order or stronger, a missing `.aq`, `.rl` or
fence passes every test. Unchecked: whether detrytus has, or could
gain, a mode that reorders within isa.md's rules. Without one, the
ordering arguments have only review as a guard.

**Third: the cost at one hart.** A request takes several uncontended
locks where it took one, and the kernel switches page tables at every
trap. Measured in phase B at 1 hart; if it is large, it bounds what
phase C can win at 3 and 6 harts.

**Fourth: the cold paths' walks.** Ending, burial and signals now walk
the table taking each record's lock in turn while holding `PROC`. They
are where an out-of-order take or a missed recheck would hide, and
where tests rarely reach at 6 harts. The order check catches the first;
the 8.1 "ending" rows aim at the second.
