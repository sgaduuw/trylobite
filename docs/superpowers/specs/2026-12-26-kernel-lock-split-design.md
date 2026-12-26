# Splitting the kernel lock: design

Issue #234. Status: design only, no code. Written 2026-12-26 against
main at 9aaec5c (#433), with the idle hand-off fix (ring an idle hart in
`resume` just before `klock_give`, not from `Proc::ready`) assumed to
land first.

Revision 2, same day. The author chose fine locks everywhere and no big
lock ("Q1: all at once"), and one boot page for nine full-size kernel
stacks ("Q3"). The first revision's reader/writer route is gone.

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
| `DEV` | one word | drivers and armed sources |
| `D[x]` | a word in process `x`'s record | `x`'s descriptor table |
| `F[x]` | a word in process `x`'s record | the futex waits in `x`'s address space |
| `P[x]` | a word in each record | the record's state machine and everything about its own waits, calls and notices |
| `M[x]` | a word in process `x`'s record | `x`'s page tables and the page fields of its record |
| `SCHED` | one word | the run queue and the idle harts |
| `SL` | one word | the sleepers' list, `next_wake`, the load averages |
| `PAGES` | one word | the free pages |
| `H[h]` | a word per hart | hart `h`'s time counters, and the running thread's run-time words |
| `CLOCK` | one word | the time-of-day offset |
| `C` | one word | the console and the log |
| `POOL` | one word | the entropy pool |

`PROC` is a lock only the cold paths take (spawn, exit, kill, wait,
thread start and end, signals, jobs, creds). It is a fine lock in the
sense that matters: no hot path (call, receive, reply, copies, read,
write, futex, the scheduler, interrupts) takes it. Q-B asks whether to
split it further.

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
| `sleepers`, `next_wake`, `next_wakeh` | `wake_sleepers`, `sleeps_until`, `wake_at`, `stuck` | `due`, `resume`, `idle` | `SL`. `resume` and `idle` read the pair under `SL`, or as high, low, high again until the high word holds; a stale time only makes the timer early or late by one wake, which `due` corrects |
| `sleep_at[]`, `nsleep` | `sleeps_until`, `wake_sleepers`, `unlist` | `any_sleeps` | `SL` |
| `run_at[]`, `run_head`, `nrun` | `enqueue`, `pick`, `unlist` | the same | `SCHED` |
| `idle_harts[]`, `nidle` | `idle`, `harts::ring` | `wake_one`, `ask_to_leave`, `stuck` | `SCHED` |
| `leaving[]` | `harts::start`, `ask_to_leave`, `hart_leave` | `pick` | `SCHED` |
| `irq_armed`, `drivers[]` | `devices::drive`, `arm`, `disarm`, `ended` | `interrupts`, `stuck`, `drives_any`, `drives` | `DEV`. `stuck` reads `irq_armed` racily under the all-idle rule (section 5.4) |
| `clock_secs`, `clock_us`, `booted` | `step_clock`, boot | `clock`, `info` | `CLOCK` |
| `load_avg[]`, `next_load`, `next_loadh` | `sample_load` | `info` | `SL`; `info` racy |
| `down`, `down_at`, `down_ath` | `down.tst` | `stuck`, `wake_sleepers`, `spawn`, `wait::leave` | `PROC` |
| `names` | `register`, `names::ended` | `lookup` | `NAMES` |
| `hart_started[]`, `hart_startedh[]` | `harts::start` | `hartinfo` | `H[h]` |
| `hart_user`, `hart_idle`, `hart_lock`, `hart_ran`, `hart_waits` | the hart itself | `hartinfo` | `H[h]`, taken by the hart itself (never contended but by `hartinfo`) |
| `hart_left`, `hart_woke` | the hart, before any lock | `ktrap`, `idle`, `hartinfo` | none, as today: the pre-lock handshake (AGENTS.md) carries over with `H[h]` in place of `K` |
| `hart_seen`, `hart_dozed` | `hartinfo` | `ktrap`, `idle` | `H[h]` |
| `state_word[]` | never | `Proc::enter` | none: constant |
| the kernel stack | every path | | per hart (stage A1) |

### 3.2 Outside `kernel/data.s`

| Data | Writers | Owning lock |
|---|---|---|
| `POOL` (`kernel/rust/trykern/src/random.rs`, a `static mut`) | `rk_random_event` (interrupts, hart 0), `rk_random_u32` (SYS_RANDOM) | `POOL` |
| The console and its lines | `kout`, `kconout` | `C` (keeps `console.tst`'s promise that driver output and kernel messages do not land in each other's lines) |
| Hart controller `HC_SEND` | `harts::ring`, any hart | `SCHED` (ringing is part of taking a hart off the idle list) |
| `HC_EVENT`, `IRQ_CLAIM`, `IRQ_COMPLETE` | hart 0 only | none: single hart by construction |
| User page tables | `space::make`, `map` (from `grow_stack`, `window`, `brk`), `devices::drive`, `space::free` | `M[x]` of the owning process. Readers (`mem::user_at`) read entries without it: an entry goes only from 0 to a page while the process lives (TRACED, `space.tst`), so a non-zero entry is final. `map` stores the entry with release order after clearing the page, and the reader's use of the entry as an address is ordered after its load (isa.md 5.5, rule 7). A reader that finds 0 takes `M[x]` and grows, as today |
| User pages | the process, devices, the kernel's copies | no kernel lock: a copy holds a pin (section 5.3), the bytes race with the process's own threads as today |

TRACED: there is no other mutable kernel state. `grep static` over
`tryst/kernel` finds only `globals.tst`'s `extern static`s, and the Rust
part has only `POOL`.

### 3.3 The process record (`PCB_*`, include/layout.s)

New words: `PCB_LOCK` (`P`), and in a process's own record
`PCB_DLOCK` (`D`), `PCB_FLOCK` (`F`), `PCB_MLOCK` (`M`), and
`PCB_PINNED` (section 5.3). Four words more a record, 243 records
(REASONED; `pages::init`'s `TABLES` grows with `PCB_SIZE`).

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
| `PCB_LISTED`, `PCB_ALARM`, `PCB_ALARMH` | `sleeps_until`, `wake_sleepers`, `unlist`; `alarm`, `ipc::ended` | `LISTED` under `SL`; the alarm's time under `P[x]` (`alarm` holds `P[x]`, then `SL`) |
| `PCB_PEER` | `call`, `pass` | `P[x]`, and the server's `P` as the call is queued (6.1) |
| Server side: `CALLERS`, `CALL_LO`/`CALL_HI` (or the calling set, Q-E), `TURN`, `SERVES`, `RETRY` | `call`, `receive`, `take`, `Proc::ready`, `retry_if` | `P[server]` |
| Notices: `PENDING`, `IRQS`, `RANG`, `CLOSED`, `SIGNALS`, `NOTES`, `NFLAGS`, `INTRS` | `rouse` and callers, `mark_held`, `take_notice` | `P[x]` |
| `PCB_INTR` | `mark_held`, `interrupted_caller` | `P[x]` |
| `PCB_MAIL`, `PCB_FULL` | `send`, `recv` | `P[receiver]` |
| `PCB_RESV`, `PCB_PINNED` | `reserve`, `fill`, `release`; the copy | `P[client]` |
| `PCB_DESCS` | `close`, `dup2`, `fdflags`, `give`, `reserve`, `fill`, `release`, `inherit`, `desc::ended`, `forget` | `D[process]` |
| `PCB_REFS`, `PCB_NAMED` (a server's handle counts) | `count`, from any process's descriptor change | none: `amoadd`, whose old value tells `unref` whether the last one went |
| Address space: `PTBR`, `ROOTPG`, `MIDPG`, `LEAFPG`, `USERPG`, `IMAGE`, `HEAP`, `STACK`, `MAPPED` | `make`, `map`, `grow_stack`, `brk`, `window`, `thread::start` | `M[process]` (`thread::start` copies `PTBR` under `PROC`, from fields set before the process ran) |
| Ending: `KILLED`, `ENDING`, `HOW`, `CODE`, `TEXIT`, `THREADS` | `thread::end`, `on_kill`, `thread::exit`, `thread::start`, `bury` | `PROC`, and `P[t]` for `KILLED` (so the kill and the waking of a blocked thread are one step). Racy reads in `ktrap` and `resume`: a kill set a moment after the read is seen at the next trap, within a slice, as a kill of a thread in user mode is today |
| Signals: `SIGNOTE` | `post`, `stop`, `renote`, `take`, `jobs` | `PROC` and `P[t]`; `resume`'s read is racy as for `KILLED`. A thread going to sleep checks it under `P[t]` (5.2) |
| Signals: `SIGPEND`, `SIGMASK`, `SIGCATCH`, `SIGIGN`, `SIGENTRY`, `SIGALRM` | `signal.tst`, `alarm` | `PROC` (`sigmask` and `sigreturn` take it: `post` reads every thread's mask) |
| Jobs, creds, loading: `PARENT`, `PGRP`, `CPGRP`, `CHELD`, `HELD`, `STOP`, `STOPWAIT`, `RUID`..`GROUPS`, `FILE`, `LOADER`, `LOADED`, `IMGSIZE`, `ENVP` | `jobs.tst`, `cred.tst`, `wait::leave`, spawn | `PROC`. `receive`'s halted test (`STOP`, `HELD`) reads racily and is rechecked when a stopped process goes on: `unpark` wakes the server, as today |
| `PCB_NAME` | `set_name`, `thread::start` | `P[x]` |
| `PCB_SPACE` | `claim` | `PROC` and `P[x]`; stable for the life of a tenant, so read without a lock by anyone holding the record alive |
| `PCB_HART`, `PCB_SLICE`, `PCB_SLICEH` | own hart | none: own |
| `PCB_CPU`, `PCB_RAN`, `PCB_TLOCK` | own hart in `ktrap`, `resume` | `H[h]` of the running hart (`proc` takes `P[x]` then that `H`) |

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
   both run under `K`.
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
   `BLOCKED` (go to `pick`) and `YIELD` (`requeue`).
4. **The kernel off the user's page table** (3.4.9): once a thread can
   be woken, run and end on another hart while this one is still in the
   kernel on its table, its root page could be freed under this hart.
   `ktrap` switches to `PTBR_BOOT` (the kernel is mapped globally, and
   every kernel access to user memory goes through the direct map,
   TRACED in `mem.tst`); `resume` switches to the next thread's, as now.
   Cost: one `csrw` a trap, and a TLB miss or two in the kernel's own
   mappings if `PTBR_BOOT`'s ASID differs (REASONED; Q-F).
5. **Lock waits are counted for every lock.** `klock_take` adds its wait
   to `hart_lock` and leaves it for `ktrap` to add to `PCB_TLOCK`. Every
   take of every lock counts into a per-hart running total that the hart
   folds into `hart_lock` and the running thread's `PCB_TLOCK` under its
   own `H[h]` (Q-C).
6. **The hold probe** (`diag-hold`) updates one table with plain stores
   in `klock_give`: it needs a table per hart (summed when printed) and a
   lock index in its reason, once holds overlap.
7. **The lock routine** takes the lock's address; in debug builds it
   records the owner (hart plus 1) and the lock's rank, and asserts the
   order of section 6 (a hart taking a lock of a rank at or below the
   last one it holds panics, except `P` locks taken lowest number
   first). This is the only deadlock check the design has.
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
| `sleep` / `wake_sleepers` | `P[sleeper]` for the state, `SL` for the list; `wake_sleepers` rechecks the state under `P` |

### 5.2 The blocking hart lets go of the thread (3.4.2)

Once a thread's sleep is published (its `P[x]` given back), another hart
may wake it and run it. So:

- The outcome is `BLOCKED` or `YIELD` (prerequisite 3), decided before
  the publish, and `schedule` reads nothing of the thread after.
- `syscall::blocks`'s signal check moves inside the sleep: the thread
  enters its blocked state and, still holding `P[x]`, looks at
  `SIGNOTE`; `post` sets `SIGNOTE` holding `P[t]` and then, under the
  same `P[t]`, interrupts a thread that is asleep. One of the two sees
  the other (both under `P[t]`).
- After the publish this hart touches only its own stack and the next
  thread it picks.

### 5.3 Copies, and the pin (3.4.3, 3.4.4)

`copyin` and `copyout` above a size (Q-A): under the locks, find the held
call, check both ranges whole with today's `chunks(..., false)` (which
may grow a stack: `M`, then `PAGES`), and set `PCB_PINNED` in the client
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
state. If any other hart is awake, the answer is "wait", at once.
`stuck` then gives `SCHED` and acts (halting, or stepping the shutdown
under `PROC`), never acting while holding `SCHED`.

### 5.5 Time counters (3.4.6)

`H[h]` replaces `K` in the handshake: the hart takes its own `H[h]`
where it took `K`, and `hartinfo` and `proc` take the `H` they read.

### 5.6 Burial (3.4.8)

`bury` runs under `PROC`. It first marks the record gone under `P[p]`
(`ST_DYING` for a process, or a gone word: Q-D), and every way to
reach a live process (`call`, `send`, `notify`, `give`, `register`)
tests liveness under the `P` (or `NAMES`) it already takes, so nothing
new arrives; then `ipc::ended`, `names::ended` and `desc::ended` walk
the table taking each record's lock in turn. A `dup2` of a descriptor
naming the dead server, in another process, either runs before
`forget` reaches that process (and is cleared with it) or after (and
finds nothing to copy), since both hold that process's `D`.

### 5.7 Page tables and the kernel's table (3.4.9)

Prerequisite 4: the kernel never runs on a user table, so a space can be
freed while another hart is in the kernel. `space::free` runs under
`PROC` with `M[x]`, after `PCB_THREADS` is 0 and no thread of it is
pinned (asserted in debug builds).

### 5.8 Walks of the whole table

`stuck`, `sample_load`, `any_waits`, `ipc::ended`, `names::wake_lookups`,
futex `wake`, `waiter`, `leave`, `free_slot`, `interrupted_caller` and
`receive`'s scan of its callers read records without holding their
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
6. `P[x]`, lowest number first when a path needs several
7. `M[x]`
8. `SCHED`
9. `SL`
10. `PAGES`
11. `H[h]`
12. `CLOCK`
13. `C`
14. `POOL`

**Out-of-order needs** are met in one of two ways, and each site says
which:

- **Collect, then act.** `wake_sleepers` collects the due sleepers
  under `SL`, gives it, then takes each `P[q]` and tests again; an alarm
  that sends SIGALRM does so with nothing held (`post` takes `PROC`
  first). `pick` pops under `SCHED`, gives it, then takes `P[q]` and
  runs `q` only if it is still `ST_READY` (today's `pick` already passes
  over a queued record that is not ready, `sched.tst`).
- **Try, else start again in order.** `receive` holds `P[p]` and finds
  caller `c` with a lower number: it tries `P[c]` once (`lr`/`sc`, no
  wait); if that fails it gives `P[p]`, takes both lowest first, and
  tests again that `c` still calls `p`.

`Proc::ready` takes `SCHED` inside the `P[x]` its caller holds, and
rings a hart under `SCHED`. Making ready a thread in `ST_CALL` (its call
failed) also changes its server's `CALLERS`: the caller holds both `P`
locks.

### 6.1 Each path's locks

REASONED. Hot paths first.

| Path | Locks, in order |
|---|---|
| `call(p, q)` (and `io`'s `call`) | `D[p's process]` for `io` only, then `P[p]`, `P[q]` lowest first; `SCHED` if `q` was in `ST_RECEIVE` |
| `receive(p)` | `P[p]`; then `P[c]` by try or restart; `SCHED` never (the caller stays blocked in `ST_REPLY`) |
| `reply(p, c)` | `D[c's process]` if `c` has reservations, `P[p]`, `P[c]`, `SCHED` |
| `pass(p, c, to)` | `D[c's process]` if reservations, `P` of the three lowest first, `SCHED` if `to` was receiving |
| copies | `P[p]`, `P[c]`, `M` and `PAGES` if a stack grows; none during the bytes; `P[c]` to unpin |
| `give`, `reserve`, `fill` | `D[c's process]`, `P[p]`, `P[c]` |
| `close`, `dup2`, `fdflags` | `D[own]`; `unref` then takes `P[server]` for the closed notice |
| futex wait | `F[own]`, `P[p]` (and `M` if a page must grow: Q-G) |
| futex wake | `F[own]`, each waiter's `P` in turn, `SCHED` |
| `send` / `recv` | `P[p]`, `P[q]` lowest first, `SCHED` |
| `notify`, `rouse` | `P[q]`, `SCHED` |
| `sleep`, `alarm` | `P[p]`, `SL` |
| timer, `requeue`, `pick`, `idle` | `P[p]` (requeue), `SCHED`; `pick` as above; `H[h]` for the counters |
| device interrupts (hart 0) | `DEV`, `P[driver]`, `SCHED`; `POOL` |
| `brk`, `window`, faults that grow the stack | `M[own]`, `PAGES` |
| `drive`, `arm` | `DEV`, `M[own]` |
| `register`, `lookup` | `NAMES`, `P[p]` (lookup's sleep), each `P[q]` to wake lookups |
| spawn, spawnw, spawnas, loadw | `PROC`, `D[parent]` (inherit), `P[child]`, `M[child]`, `PAGES` |
| `exit`, kill, faults that end, `release`, `bury` | `PROC`, then per record `D`, `P`, `M`, `PAGES`, `DEV`, `NAMES` as each step needs, one record at a time, in this order |
| signals (`post`, `sigaction`, `sigmask`, `sigreturn`, `take`) | `PROC`, each thread's `P`, and its server's `P` for `mark_held` (lowest first) |
| `wait`, `waitpid`, `join`, thread start and exit | `PROC`, `P` of each record changed |
| jobs, creds, `stepclock` | `PROC`; `CLOCK` for the clock |
| `proc`, `hartinfo`, `info` | `P[x]` then `H`; `H[h]`; leaf counters racily or under their leaf locks |
| console output, `log` | `C` |
| hot-plug (hart 0) | `SCHED`, `H[h]` |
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

- **B1. Leaves:** `PAGES`, `C`, `POOL`, `CLOCK`, `H[h]`, `ticks` by
  `amoadd`.
- **B2. Address spaces:** `M[x]`, the release-ordered `map`.
- **B3. The scheduler:** `SCHED`, `SL`; `pick`'s pop-then-lock;
  `wake_sleepers`' collect-then-act; `stuck` (5.4); `idle`'s list.
- **B4. Records:** `P[x]` at all 43 state changes and every field of
  3.3 it owns, `try`-or-restart in `receive`, burial's gone mark.
- **B5. Descriptors, futexes, names, devices:** `D[x]`, `F[x]`,
  `NAMES`, `DEV`; the `amoadd` handle counts.
- **B6. The cold paths:** `PROC` at spawn, ending, signals, wait, jobs,
  creds, shutdown.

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
  copies' locked parts.
- **C2.** The timer, `pick`, `requeue`, `idle`.
- **C3.** futex, `send`, `recv`, `notify`, device interrupts.
- **C4.** Everything else, and `K` itself deleted: `ktrap` and `resume`
  take no global lock, the other harts wait for init on a boot word
  instead of on `K` (`kentry`, `ksecondary`).

A path without `K` runs beside paths that still take it; that is safe
because every shared word is guarded by its owning lock in both
(REASONED: it is the definition of phase B's coverage). If the author
reads "all at once" as one switch instead, C1 to C4 collapse into one
PR; Q-H asks.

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
  hits the window every run (Q-I).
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
| "c's call waits for q" | `call`, `pass` | `receive`, `ended`, `unpark`, `Proc::ready` | `calls(c, q)` (or the calling set, Q-E) |
| A pin | the copy | `thread::end`, `space::free`'s assert | `pin`, `unpin`, `pinned` |
| "x is alive and can be reached" | `claim`, burial's gone mark | `call`, `send`, `notify`, `give`, `register` | `Proc::lives`, tested under the lock the caller holds |
| Which lock owns a word | section 3 | the debug assertions | one `owner_of`-style table per subsystem, beside the assertions |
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
  the httpd workers, `SCHED`, `PAGES`, `PROC`.
- `ps -o pid,name,time,sys,lock` for ipd's main thread, netd and the
  httpd workers; `top`'s `lk` in a separate run.
- One hart: `make benchmark`'s step count (deterministic) before and
  after, and httpbench at 1 hart.

| PR | Expect (REASONED) | Falsified by |
|---|---|---|
| A1, A2 | no change beyond the passes' spread | a throughput change; a guard word overwritten |
| A3 | copies' held ticks fall to their checks and unpin; big4 at 6 harts no longer below 3 harts | copy held ticks not falling |
| B1 to B6 | throughput flat at 3 and 6 harts (`K` still the limit); a step cost at 1 hart, since each request now takes several locks where it took one | more than a few percent at 1 hart, which would also bound phase C's gain |
| C1 | ipd's PI_LOCK at 6 harts falls well below 27 to 29%; `P[ipd]` busy becomes ipd's ceiling | `K` still busy above half: a hot path still takes it |
| C2 | idle and pick holds leave `K`; `SCHED` busy measured | `SCHED` busy near `K`'s old figure: the run queue is the new single lock |
| C3, C4 | the rest; `K` gone | |

## 10. Questions for the author

Q1 and Q3 are answered (fine locks everywhere, no big lock; one boot
page of nine full-size stacks). Lettered now, so they don't collide with
the old numbers.

- **Q-A. How big must a copy be before it runs without locks?** Giving
  the locks up and taking them again costs a few lock operations, so a
  copy of a few trytes is cheaper done inside the lock. A low threshold
  frees the lock for more copies but adds lock traffic to small ones; a
  high one leaves small copies holding the lock. The suggestion is to
  measure hold time against size on A3's branch and set it where the two
  cross; a page is the first guess. Costs nothing to change later.
- **Q-B. One lock for all the cold paths (`PROC`), or several?** One
  lock means spawn, exit, kill, wait, signals and job control all queue
  behind each other, which is simple to reason about and costs little if
  they are rare, as they are under httpbench (REASONED: they are not in
  the measured hold table). Several (say, a lock per process family)
  would let unrelated spawns and exits run at once, at the cost of more
  orderings to get right in the hardest code. Suggested: one, split
  later if the probe shows it busy.
- **Q-C. What should `ps -o lock` and `top`'s `lk` count?** With one
  lock they count waiting for it. With many, they can count waiting for
  any of them (one number, comparable with today's), or only some. The
  suggestion is the sum of all, with the hold probe breaking it down by
  lock; the cost is that the number's meaning changes slightly across
  the release that lands phase C.
- **Q-D. How does a process being buried say "gone" to new callers?**
  Either it enters `ST_DYING` earlier than today (a state change that
  wait and the tests see) or it gets a separate one-word mark. The state
  is fewer words and one fewer thing to test, but moves a state other
  code reads; the mark changes nothing visible. Suggested: the mark.
- **Q-E. How does `receive` find its callers?** Today it scans the
  records between the lowest and highest caller. Without the big lock
  that scan still works, as long as each caller it finds is checked
  again under that caller's lock. The alternative is a set of calling
  slots kept in the server's own record (243 trytes each, about three
  more pages of tables), which `receive` scans without looking at other
  records at all. The scan is the smaller change; the set is simpler to
  reason about and likely faster for a busy server. Suggested: the set,
  as the long-lived fix; the scan is the quick one.
- **Q-F. Should the kernel switch to the boot page table on every
  trap?** It must not keep running on a process's table once that
  process can end on another hart. Switching at every trap costs one
  register write a trap and maybe a few TLB misses; the other way is to
  make freeing wait until no hart has that table loaded, which costs
  nothing per trap but adds a wait to every process's end and a word per
  hart. Suggested: switch at every trap, and measure the step cost at 1
  hart in A2.
- **Q-G. Should a futex wait ever grow the stack?** Today the futex
  check reads user memory through the same lookup that grows a stack.
  Allowing it under the futex lock means taking the address-space and
  page locks inside it; refusing (and treating a missing page as a
  fault, or retrying with the locks in order) is simpler. Suggested:
  retry in order; it never happens in practice, since a futex word is
  in memory the thread has already used.
- **Q-H. Drop the big lock path by path, or all in one switch?** Path by
  path (C1 to C4) measures and tests each new concurrency alone and
  gives a speedup per PR; one switch is one PR that turns everything on
  at once, with one large measurement and one large debugging surface.
  The end state is the same. Suggested: path by path.
- **Q-I. A test-only hold point inside the unlocked copy?** Without it,
  "the client was killed in the middle of a copy" happens only when
  timing allows, so a test of it may pass without testing anything. With
  it, a debug build waits at a known point until the test releases it,
  so the case is tested every run. Costs a few lines in debug builds
  only. Suggested: yes.
- **Q-J. Where does the idle hand-off wake-up go?** The fix landing now
  rings an idle hart just before the big lock is given back, so the
  woken hart doesn't queue behind it. Without the big lock, a woken hart
  queues only on the run queue's lock. Ringing at once when work is
  queued (simplest) may wake harts that find nothing again; ringing on
  the way back to user mode (today's fix, moved) keeps the wake-ups few.
  Suggested: keep the fix's placement, under `SCHED`, and measure idle
  holds at 6 harts in C2.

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
