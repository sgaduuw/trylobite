# Splitting the kernel lock: design

Issue #234. Status: design only, no code. Written 2026-12-26 against
main at 9aaec5c (#433), with the idle hand-off fix (ring an idle hart in
`resume` just before `klock_give`, not from `Proc::ready`) assumed to
land before stage 1.

Every claim is labelled. **MEASURED**: a figure from a run, with where
it was run. **TRACED**: read in the code at 9aaec5c, with the file.
**REASONED**: argued, not run and not fully traced. Nothing here was
run on coruscant.

## 1. What the measurements say, and what follows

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

So the order is: copies first (one lock still, but not held for the
bytes), then a lock that lets the short hot paths run on several harts
at once, then those paths one group at a time.

## 2. The approach in one paragraph

Keep one kernel lock `K`, and make it a reader/writer lock: **shared**
mode for the paths a stage has converted, **exclusive** mode for
everything else. Each converted path also takes the fine locks for the
data it writes. Two rules make this safe while most of the kernel is
unchanged (REASONED, argued in section 5):

- **R1, exclusive is everything.** An exclusive holder runs alone: no
  other hart is in the kernel in either mode, so it needs no fine lock
  and its code is exactly today's.
- **R2, shared code may read without a lock anything whose writers all
  hold `K` exclusive.** It takes a fine lock only for data some other
  shared path writes.

Each stage moves some system calls (and the scheduler) from exclusive
to shared, and its review is an audit of what those paths write. The
long-lived alternative, fine locks everywhere and no `K`, is what this
converges to if every path is converted; the reader/writer `K` is what
lets it be done one PR at a time without touching the cold paths
(spawn, exit, kill, signals, wait, jobs, names) at all. Open question
Q1 asks the author to confirm this direction.

## 3. Kernel state and what protects it today

Today every item below is protected by the one lock `klock`
(`kernel/lock.s`), with the exceptions marked. "Writers" and "readers"
are TRACED from `tryst/kernel/*.tst` and `kernel/*.s` at 9aaec5c.

### 3.1 Globals in `kernel/data.s`

| Data | Writers | Readers | Notes |
|---|---|---|---|
| `klock` | `klock_take`/`klock_give` | the same | the lock itself |
| `ticks` | `on_timer` (trap.s), every hart | `info` (SI_TICKS), `pick` halt message | read-modify-write: needs `amoadd` once timers run shared |
| `free_head`, `free_count`, `fresh_page` | `pages::take`, `pages::free` | `spawn`, `brk`, `window`, `grow_stack` (via `user_at`), `info`, boot report | the page allocator; `grow_stack` is reached from `mem::user_at`, so **any copy or user-memory read may allocate** (TRACED, `mem.tst`, `space.tst`) |
| `ram_pages`, `nprog`, `procs_at`, `epochs_at`, `seen_at`, `sleep_at`, `run_at`, `log_base` | boot only (`pages::init`, `log_init`) | everywhere | constant after boot: no lock needed |
| `next_slot` | `spawn::claim`, `spawn_init` | `free_slot` | slot allocation |
| `epochs_at[slot]` | `claim` | `resume` | ASID epochs; the lock orders the copying hart's text stores before another hart's `fence.i` (trap.s comment at `resume`) |
| `seen_at[hart][slot]` | `resume`, own row only | `resume`, own row | per hart: no lock needed |
| `log_pos`, the log page | `kout` (console.s) | `info::log` | read-modify-write |
| `numbuf` | `kputn` | `kputn` | **one shared scratch buffer** for printing numbers |
| `sleepers`, `next_wake`, `next_wakeh` | `sched::wake_sleepers`, `sleeps_until`, `wake_at`, `stuck` | `due`, `resume` (sets `stimecmp`), `idle` | two-word time: a torn read is possible without a lock |
| `sleep_at[]`, `nsleep` | `sleeps_until`, `wake_sleepers`, `unlist` | `any_sleeps` | the sleepers' list |
| `run_at[]`, `run_head`, `nrun` | `enqueue`, `pick`, `unlist` | the same | the run queue |
| `idle_harts[]`, `nidle` | `idle` (sched.s), `harts::ring` | `wake_one`, `ask_to_leave` | idle hart list |
| `leaving[]` | `harts::start`, `ask_to_leave` (hart 0), `hart_leave` | `pick` | |
| `irq_armed`, `drivers[]` | `devices::drive`, `arm`, `disarm`, `ended` | `interrupts`, `stuck`, `wait::drives_any`, `devices::drives` | |
| `clock_secs`, `clock_us`, `booted` | `step_clock`, boot | `clock`, `info` | |
| `load_avg[]`, `next_load`, `next_loadh` | `sample_load` (from `due`) | `info` | |
| `down`, `down_at`, `down_ath` | `down.tst` | `stuck`, `wake_sleepers`, `spawn`, `wait::leave` | shutdown |
| `names` | `names::register`, `names::ended` | `lookup` | |
| `hart_started[]`, `hart_startedh[]` | `harts::start` | `hartinfo` | |
| `hart_user`, `hart_idle`, `hart_lock`, `hart_ran`, `hart_waits` | the hart itself (`ktrap`, `idle`, `klock_take`, `resume`) | `hartinfo` | **each hart writes only its own**, under the lock, and readers read under it (docs/kernel.md, Harts) |
| `hart_left`, `hart_woke` | the hart itself, **before** it takes the lock | `ktrap`, `idle`, `hartinfo` | the one documented pre-lock write (AGENTS.md, "One kernel lock") |
| `hart_seen`, `hart_dozed` | `hartinfo` (`info.tst`, `user_end`, `idle_end`) | `ktrap`, `idle` | |
| `state_word[]` | never (a table) | `Proc::enter` | constant |
| kernel stack (`kstack_top`, one) | every kernel path | | **one stack for all harts**, "ours while we hold the lock" (trap.s line 58). `KSTACK_ROOM` 2187 trytes |

### 3.2 Outside `kernel/data.s`

| Data | Writers | Notes |
|---|---|---|
| The entropy pool, `POOL` (`kernel/rust/trykern/src/random.rs`, a `static mut`) | `rk_random_event` (device interrupts, hart 0), `rk_random_u32` (SYS_RANDOM, any hart) | both callers say "under the kernel lock" in a SAFETY comment (TRACED, `devices.tst`, `syscall.tst`) |
| The console device word and its line | `kout`, `kconout` | `console.tst`: driver output and kernel messages are kept from landing in each other's lines by the lock |
| Hart controller: `HC_SEND` | `harts::ring`, any hart | MMIO, per target hart |
| Hart controller: `HC_EVENT`, interrupt controller `IRQ_CLAIM`/`IRQ_COMPLETE` | hart 0 only | already single-hart by construction |
| User page tables (root, mid, leaf pages) | `space::make`, `map` (from `grow_stack`, `window`, `brk`), `devices::drive`, `space::free` | read by `mem::user_at` everywhere. **Entries only go from 0 to a page while the process lives; nothing unmaps until `space::free`** (TRACED, `space.tst`): this is what stage 1 rests on |
| User pages | the process, devices (DMA), and the kernel's copies (`copy_mem`, `Span::put`, spawn's loader, signal frames) | |

TRACED: there is no other mutable kernel state. `grep static` over
`tryst/kernel` finds only the `extern static`s of `globals.tst`, and the
Tryst kernel keeps no globals of its own; the Rust part has only `POOL`.

### 3.3 The process record (`PCB_*`, include/layout.s)

Grouped by who writes them. "Own" means the hart running the thread,
which today is safe without the lock only in `ktrap` before
`klock_take` and in `resume` after `klock_give` (trap.s header).

| Fields | Writers | Readers outside the writer |
|---|---|---|
| Saved registers `PCB_SP`..`PCB_PC` (incl. `PCB_A0`..`A5`) | own (`ktrap`, `resume`); and **whoever wakes a blocked thread**: `take` (server's own A regs), `reply` (client's A0..A3), `ipc::ended` (callers' A0), `send` (receiver's A0, A1), futex `wake`, `interrupt` (E_INTR), `bury`/`hand_over`, `join_now`, `jobs::stopped`, `thread::start`, `deliver`/`sigreturn` | the waker reads the blocked thread's arguments (`take` reads the caller's A2..A5) |
| `PCB_STATE`, `PCB_SINCE`, `PCB_TRUN`..`PCB_TOTHER` | `Proc::enter` only (tests/test_proc_times.py checks it), called from every subsystem: 43 call sites (TRACED, a grep for `enter(ST_`, `.ready()` and `retry_if(`, less the definition) | `pick`, `stuck`, `any_waits`, `sample_load`, `first_caller`, `callers_in`, `client_of`, `ended`, `wake`, `waiter`, `leave`, `free_slot`, `interruptible`, `procinfo` |
| `PCB_QUEUED`, `PCB_LISTED` | `enqueue`, `pick`, `sleeps_until`, `wake_sleepers`, `unlist` | the same |
| `PCB_PEER` | `call`, `pass` | `client_of`, `first_caller`, `callers_in`, `ended`, `interrupted_caller`, `unpark`, `Proc::ready` |
| Server side: `PCB_CALLERS`, `PCB_CALL_LO`, `PCB_CALL_HI`, `PCB_TURN`, `PCB_SERVES`, `PCB_RETRY` | `call`, `receive`, `take`, `Proc::ready`, `retry_if` | `resume` (RETRY), `ipc::ended` (SERVES) |
| Notices: `PCB_PENDING`, `PCB_IRQS`, `PCB_RANG`, `PCB_CLOSED`, `PCB_SIGNALS`, `PCB_NOTES`, `PCB_NFLAGS`, `PCB_INTRS` | `rouse` and its callers (`notify`, `devices::interrupts`, `wake_sleepers`, `desc::unref`, `ipc::ended`), `mark_held`; cleared by `take_notice` | |
| `PCB_INTR` (a thread's) | `mark_held`; cleared by `interrupted_caller` on the server's hart | |
| `PCB_MAIL`, `PCB_FULL` | `send`, `recv` | |
| `PCB_RESV` (a thread's) | `reserve`, `fill`, `release` | |
| `PCB_DESCS` (a process's) | `close`, `dup2`, `fdflags` (the process's threads), `give`, `reserve`, `fill`, `release` (a server holding a call of it), `inherit` (spawn), `desc::ended`, `forget` | `io` (read, write, iocall) |
| `PCB_REFS`, `PCB_NAMED` (a server's handle counts) | `named`, `count`, from every descriptor change of any process | `desc::ended` |
| Address space: `PCB_PTBR`, `ROOTPG`, `MIDPG`, `LEAFPG`, `USERPG`, `IMAGE`, `HEAP`, `STACK`, `MAPPED` | `space::make`, `map`, `grow_stack`, `brk`, `window`, `thread::start` | `mem::user_at`, `resume` (PTBR) |
| Ending: `PCB_KILLED`, `PCB_ENDING`, `PCB_HOW`, `PCB_CODE`, `PCB_TEXIT`, `PCB_THREADS` | `thread::end`, `on_kill`, `thread::exit`, `thread::start`, `bury` | `ktrap`, `resume` (KILLED), `wait::release` |
| Signals: `PCB_SIGNOTE`, `SIGPEND`, `SIGMASK`, `SIGCATCH`, `SIGIGN`, `SIGENTRY`, `SIGALRM` | `signal.tst` (post writes every thread's SIGNOTE, including threads **running on other harts**), `alarm` | `resume` (SIGNOTE), `first_caller`, `syscall::blocks` |
| Jobs and creds: `PCB_PARENT`, `PGRP`, `CPGRP`, `CHELD`, `HELD`, `STOP`, `STOPWAIT`, `RUID`..`GROUPS` | `jobs.tst`, `cred.tst`, `wait::leave`, spawn | `first_caller` (HELD, STOP through `halted`) |
| Loading: `PCB_FILE`, `LOADER`, `LOADED`, `IMGSIZE`, `ENVP` | spawn | `loadw` |
| `PCB_ALARM`, `PCB_ALARMH` | `alarm`, `wake_sleepers`, `ipc::ended` | `wake_sleepers`, `any_sleeps` |
| `PCB_NAME` | `procinfo::set_name`, `thread::start` | `procinfo` |
| `PCB_SPACE` | `claim` only | everywhere (`Proc::space`): **stable for the life of a tenant** |
| `PCB_HART`, `PCB_SLICE`, `PCB_SLICEH` | own (`resume`, `pick`) | `ktrap` (HART), `SYS_HART` |
| `PCB_CPU`, `PCB_RAN`, `PCB_TLOCK` | own (`ktrap`, `resume`, under the lock) | `procinfo` |

### 3.4 Invariants the lock holds today, beyond mutual exclusion

TRACED unless marked.

1. **A blocked thread is touched only by its waker, and the waker
   decides atomically.** `call` tests `q.state() == ST_RECEIVE` and
   `receive` enters `ST_RECEIVE` after finding no caller; the lock makes
   the pair one step, so no wake-up is lost (`ipc.tst`). The same holds
   for `futex` (its header says so), `recv`/`send`, `lookup`/`register`,
   `wait`/`bury`, `join`/`bury`.
2. **The hart that blocks a thread reads its state afterwards.**
   `schedule` (sched.s) reads `PCB_STATE(s0)` after the system call to
   choose between `requeue` and `pick`, and `syscall::blocks` reads
   `PCB_SIGNOTE` and may call `interrupt_sleeper` after the call has
   gone to sleep. Safe today only because nobody else can wake the
   thread before this hart gives the lock up.
3. **An address space outlives every copy into it.** `copy_mem` runs
   under the lock, and pages go back only in `wait::release`, under it.
4. **`wait::release` frees pages only when no thread of the space is
   left** (`PCB_THREADS`), and a thread in `ST_REPLY` leaves only by its
   server's `reply`/`pass`, its server's end (`ipc::ended`), or its own
   process's end (`thread::end` readies every thread with `state < 0`).
   `interruptible` excludes `ST_REPLY` (`signal.tst`), and `unpark` wakes
   only `ST_STOPPED` and `ST_CALL` threads. This list is the basis of the
   stage 1 pin.
5. **Text copied by spawn is visible to another hart's `fence.i`**
   because the copying hart's lock release precedes the running hart's
   acquire (trap.s, `resume` comment).
6. **The per-hart time counters are written by their hart and read by
   `hartinfo`/`proc` under the same lock**, with the pre-lock
   `hart_left`/`hart_woke` handshake (AGENTS.md; tests/test_proc_times.py).
7. **`stuck` sees a still table.** It decides to power off or report a
   deadlock from one walk of every record (`sched.tst`).

## 4. Prerequisites: what assumes one hart in the kernel

TRACED, each with what it needs.

1. **One kernel stack.** `la sp, kstack_top` in seven places: `ktrap`,
   `retry` and `kpanic` (trap.s), `kentry` and `ksecondary` (entry.s),
   `abort` and `k$tryst_panic` (rt.s). Needs a stack per hart, found
   from `tp` (which `ktrap` loads from `PCB_HART` before any lock). Room:
   MEASURED on this laptop by assembling `shell.s` at 9aaec5c with the
   pinned detrytus 6383 and `--listing`, the kernel data ends about
   17,800 trytes below `kstack_top` (data from `ticks` at -442866 to
   about -440980; `kstack_top` at -423183). Nine stacks of 2187 do not
   fit there (19,683); nine of one ninth of a page do fit in **one page
   taken at boot** beside the tables (`pages::init`, `TABLES`), reached
   through the direct map. Recommended: that page, `KSTACK_ROOM` stays
   2187 a hart. The deepest kernel call is not measured (open question
   Q3).
2. **`numbuf`**, `kputn`'s scratch buffer, shared by every hart: put it
   on the stack, or under the console lock (below).
3. **`kout`'s `log_pos` read-modify-write and the console's lines**:
   a console lock `C`, a leaf lock, or exclusive mode for every print.
   Prints are rare on the hot paths (exit, faults, boot, hot-plug).
4. **`POOL`**, the entropy pool: its own leaf lock, or SYS_RANDOM and
   device interrupts stay exclusive.
5. **`ticks`**: `amoadd` (it is only a count).
6. **The time counters' rule (3.4.6)** stays true if `hartinfo` and
   `proc` are exclusive, since then no hart is in the kernel while they
   read. They must stay exclusive.
7. **Invariant 3.4.2**: before any wake-up can happen on another hart,
   the system-call result must say what this hart does next (block,
   yield, go on) without reading the thread's record again. Today's
   result `SCHEDULE` covers both "blocked" and "yielded"
   (`syscall.tst`); it splits into `BLOCKED` (go to `pick`) and `YIELD`
   (`requeue`), and `blocks()`'s signal check moves before the sleep is
   published (section 6, stage 4).
8. **`stuck` (3.4.7)** needs exclusive mode for its full walk.
9. **`resume`'s `stimecmp` from `next_wake`** and **`idle`'s** reads of
   `sleepers`: two words, written by the sleepers' code; stable while
   that code is exclusive (R2).
10. **The lock wait counts.** `klock_take` adds the ticks it waited to
    `hart_lock` and leaves them in `t1` for `ktrap` to add to
    `PCB_TLOCK`. Every lock take of every mode and every fine lock must
    count, or PI_LOCK and HI_LOCK stop meaning "waited for the kernel's
    locks". One routine does both (section 8).
11. **The hold probe** (`diag-hold`) keeps one table, `hold_tab`, by
    reason, and updates it with plain loads and stores in `klock_give`.
    Correct only while holds never overlap; from stage 2 on, holds do.
    It needs a table per hart, summed when printed, and a lock index in
    its reason.
12. **Documentation that states the rule**: AGENTS.md "One kernel
    lock", the header of `kernel/lock.s`, trap.s's "ours while we hold
    the lock", docs/kernel.md Harts ("Each hart writes only its own
    counters, under the kernel lock"), `console.tst`, `thread.tst`'s
    futex paragraph, and every "under the kernel lock" SAFETY comment
    (`grep -rn 'kernel lock' tryst/kernel kernel`). Each stage updates
    those its change makes untrue.

## 5. The reader/writer `K`, and why R1 and R2 hold

REASONED from detrytus `docs/isa.md` 5.5 and 7.9 (RVWMO-like weak model;
`lr`/`sc`, AMOs with `.aq`/`.rl`, `.aqrl` sequentially consistent with
each other; `wrs` sleeps until the reserved word may have changed).

Shape (a "big reader lock", one flag per hart):

- `K.writer`: one word, 1 while a hart holds or wants exclusive.
- `K.reader[h]`: one word per hart, 1 while hart `h` holds shared.
- **Shared take**: `amoswap.aqrl reader[h] = 1`, then `lr.aq` of
  `writer`. 0: held. 1: `amoswap.rl reader[h] = 0`, `wrs` on `writer`
  until 0, start again. **Shared give**: `amoswap.rl reader[h] = 0`.
- **Exclusive take**: `lr`/`sc.aq` `writer` from 0 to 1 (`wrs` while
  another writer has it), then for each other hart `lr` its
  `reader[k]` and `wrs` until 0. **Exclusive give**:
  `amoswap.rl writer = 0`.
- A reader's raise-then-look and a writer's raise-then-look are both
  `.aqrl`/`.aq` pairs, so in the global memory order at least one of
  them sees the other's flag: never a reader and a writer at once.
  Writers win ties, so a stream of readers cannot starve an exclusive
  path. Readers never write a shared word, so they do not contend with
  each other.

**R1.** An exclusive holder has drained every `reader[k]`; a fine lock
is only ever taken by a hart holding `K` shared (rule F1 below), so no
fine lock is held and no shared path is running. Exclusive code is
today's code, unchanged, and needs no fine lock. Its stores are ordered
before the next shared holder's reads by its `.rl` give and their
`.aq` look at `writer` (which also keeps invariant 3.4.5 for spawn's
text).

**R2.** A word whose every writer holds `K` exclusive cannot change
while any hart holds it shared, so shared code reads it with plain
loads. This covers, from stage 3 on: `PCB_KILLED`, `PCB_SIGNOTE`,
`PCB_INTRS`, `PCB_SPACE`, the signal, job and cred words, descriptors
(until a stage makes their writers shared), the page tables (until a
shared path maps), `sleepers`/`next_wake` (until the sleepers' stage),
`down`, `drivers`, `leaving`.

**F1, fine locks.** Taken only while holding `K` shared, in the fixed
order of section 7, never while holding `K` exclusive.

**Upgrade.** A shared path that finds it needs exclusive mode must
decide **before it writes anything**, give back its fine locks and `K`
shared, take `K` exclusive and run the system call again from its saved
registers, the way `retry` already runs one again. Its result code is
`UPGRADE`. "Decide before you write" is checked in review for every
shared path; a path that cannot decide early is not converted.

**Choosing the mode.** `ktrap` guesses from the cause and the system
call number (one table, `shared_ok`, section 8), takes `K` in that
mode, and the dispatcher checks the rest of the predicate under it
(`PCB_KILLED`, `PCB_SIGNOTE` and `PCB_INTRS` zero: all exclusive-written,
so stable once shared is held, by R2) and upgrades if it fails.
`resume`'s `on_kill` and `on_signal` branches also upgrade. Exclusive is
always correct, so a wrong guess costs time, never correctness.

## 6. The stages

Each stage is one PR, leaves the kernel correct at 1, 3 and 6 harts,
and is measured alone (section 9). Lock order and pins are per stage;
section 7 collects the order.

### Stage 0: one kernel stack per hart, and the instruments

**Changes.** A page of nine stacks taken at boot; the seven
`kstack_top` sites find this hart's from `tp`. `numbuf` onto the stack.
The lock routines take the lock's address and count waits through one
routine (prerequisite 10). The `SCHEDULE` result splits into `BLOCKED`
and `YIELD` (prerequisite 7), with `schedule` no longer reading
`PCB_STATE(s0)` for a blocked thread. The hold probe gets per-hart
tables and a lock index, rebased on main (for measurement only, as
`diag-hold` is).

**Locks.** Still the one lock, held exactly as today.

**Correct because** nothing runs concurrently that did not before
(REASONED). The stack change is visible only if a stack overruns: the
deepest kernel call must be measured (Q3).

**State dimensions.** Harts 1, 3, 6, and hot-plug (a hart joining,
leaving while others are in the kernel); panic on a hart other than 0
(`kpanic`, `k$tryst_panic`, `abort` each on its own stack); `retry`
(a server woken in `receive`/`lookup`); a yield against a block.

**Test matrix.** The existing suite at `--harts 1` and with `--threads
--harts 6`; `tests/test_harts.py` hot-plug cases; one test per
kernel-stack site (panic paths reach `halt` with the message); a test
that yield and block take their own paths (a mutant of the split, both
going to `requeue`, must fail: a blocked thread run while blocked).

**Shared predicates.** `kstack_of(hart)`: the one function every stack
site uses, produced by boot's page and validated by a debug assert
(`sp` inside this hart's stack) in `ktrap`. The result codes
`RESUME`, `BLOCKED`, `YIELD`, `RELEASE` (and later `UPGRADE`): one set
of names in `include/layout.s`, produced by `syscall.tst` and consumed
by `kernel/syscall.s`.

### Stage 1: copies outside the lock

**What changes.** `copyin` and `copyout` above a size threshold (Q2)
do three things: under `K`, find the held call (`client_of`), check
both ranges whole with today's `chunks(..., false)` (which may grow a
stack and so allocates under `K`, as now), and **pin** the call; give
`K` and copy, walking the same ranges with a lookup that never grows;
take `K` again and unpin. Small copies stay as today: two lock ops cost
more than a short copy (REASONED; Q2 says how to choose).

**Locks.** `K` (still a plain lock: stage 2 has not happened). The copy
holds none.

**Pin.** A word `PCB_PINNED` in the client thread's record, set and
cleared under `K` by the server thread that holds the call. While it is
set:

- The call cannot end by `reply` or `pass`: only the server thread `p`
  holding it can do those (`client_of` tests `PCB_PEER == p.pid()`, the
  thread), and `p` is busy copying.
- The call cannot end by the server ending: `ipc::ended(p)` runs from
  `p`'s burial, after `p` itself has left the kernel and been released.
  **A server thread cannot end while it is in the kernel.** If its
  process is killed during the copy, `thread::end` sets `p`'s
  `PCB_KILLED`; `p` finishes the copy, unpins, returns, and `resume`
  sends it to `on_kill` (TRACED, trap.s `resume`).
- The call cannot end by the client's process ending: `thread::end`
  readies every thread with `state < 0`; **it skips a pinned thread**,
  which is in `ST_REPLY` and has `PCB_KILLED` set, and the unpin readies
  it if `PCB_KILLED` is set. Until it runs `on_kill` and is released it
  counts in `PCB_THREADS`, so its space is not freed (`wait::release`,
  invariant 3.4.4). The client's pages therefore outlive the copy.
- Nothing else moves a thread out of `ST_REPLY` (invariant 3.4.4,
  TRACED). The stage's review re-greps `.ready()`, `retry_if` and
  `enter(` for any new one.

The server's own pages outlive the copy because `p` is a live thread of
its space (`PCB_THREADS`).

**Why the unlocked walk is safe.** Every leaf entry it reads was found
non-zero under `K` by this hart, and entries are not cleared while the
space lives (3.2). The walk reads the same words again, so it needs no
ordering with other harts' mapping of other entries (REASONED; a
lookup that found 0 would be a bug, so the no-grow lookup asserts
non-zero in debug builds). The bytes themselves race with the
processes' own threads and with devices exactly as they do today.

**What else moves.** AGENTS.md's "Every path from trap entry to
`resume` runs holding it" gains its first exception, and docs/kernel.md
says copies run unlocked. The idle hand-off fix rings only in `resume`;
whether the mid-call give should ring is Q7.

**State dimensions.**
- Direction: copyin, copyout.
- Size: below the threshold (locked path), at it, a page, many pages.
- Page shape: all mapped on both sides; stack growth needed on the
  client side, on the server side; a range partly unmapped (E_FAULT,
  nothing copied).
- Client: a process; a thread of a process with several.
- During the copy, the client: nothing; killed (SIGKILL from a third
  process); its process exits from another thread; another thread of
  it faults; another thread of it grows its stack or heap (`brk`).
- During the copy, the server: nothing; its process killed; a sibling
  thread calls `exit`.
- Same space: a thread copying from a sibling thread that called it.
- Harts: 1, 3, 6, with `--threads`.

**Test matrix.** The cross product above is 2 x 4 x 4 x 2 x 6 x 3 x 2 x 3
(far too many as runs); the guard matrix is pairwise over the axes,
plus every row of "during the copy" at the largest size and 6 harts,
since that is where the race window is. Each "during the copy" row
asserts: the copy returns 0 or E_FAULT as the ranges say; the client's
end is reported as it would be (WAIT_KILLED, the exit code); no page is
freed while pinned (a debug assert in `space::free` that no thread of
the space is pinned, run under `FSD_CHECKS=1`); and the server's next
`reply` for a killed client gives E_NOPROC. Watch each fail: with the
`thread::end` skip removed, the debug assert must fire. Hitting the
window needs either a wide copy and many tries, or a debug-only hold
point in the unlocked copy that a test releases (Q6, recommended).

**Shared predicates.** `holds(p, c)`: "server thread `p` holds `c`'s
call", the one test `client_of`, `give`, `reserve`, `fill`, `pass` and
the pin's asserts use (today `client_of`'s body). `pin`, `unpin` and
`pinned(c)`: `thread::end` asks `pinned`, never the field.

### Stage 2: `K` becomes reader/writer, every path exclusive

**What changes.** `klock_take`/`klock_give` become the exclusive take
and give of section 5, and the shared take and give exist, used by
nothing yet. The probe counts exclusive drains (how long a writer
waited for readers: zero in this stage).

**Correct because** every path is exclusive: behaviour is today's
(REASONED). This stage exists to measure the new lock's cost on its
own (a writer now looks at nine reader flags) and to review the lock
alone. It may merge into stage 3 if the author prefers (Q8).

**State dimensions.** Harts 1, 3, 6; hot-plug (a hart that leaves
with its reader flag 0; a hart joining while a writer drains).

**Test matrix.** The suite at 1 and 6 harts with `--threads`. A
two-hart litmus test of the lock alone (a guest program cannot take
kernel locks, so this is a detrytus-level test of the instruction
sequence, or a kernel debug self-test at boot): reader and writer never
both inside. Its mutant (drop `.aqrl` on the reader's raise) must fail
under a weak-order emulator; see the riskiest assumption.

**Shared predicates.** The lock words' layout (`K.writer`,
`K.reader[h]`, hart entry `h + HART_MAX`): one set of names in
`include/layout.s`, used by the take, give and the probe.

### Stage 3: the scheduler and the trivial calls run shared

**What becomes shared.** `on_timer` (`slice_end`, `ticks` by
`amoadd`, `schedule`), `requeue`, `pick`, `idle`, `hart_leave`, and the
system calls that only read the caller's own record or the machine:
`getpid`, `gettid`, `hart`, `yield`, `clock`, `monotonic`.

**Fine lock.** `SCHED`, a leaf below the record locks of stage 4.
It guards `run_at`, `run_head`, `nrun`, every `PCB_QUEUED`,
`idle_harts`, `nidle`, and the state of every `ST_READY` record (into
and out of `ST_READY`).

**What stays exclusive inside these paths.** `due()`: when a sleeper's
time or a load sample is due (both tests read exclusive-written words,
so they are stable under R2), the path upgrades. `stuck()`: in shared
mode it answers "wait" at once if another hart is in the kernel or
running a process (`nidle` against the harts present, under `SCHED`),
and upgrades only when this hart may be the last awake, since only then
can the answer be "halt" or "deadlock" (3.4.7). Hot-plug events and
device interrupts on hart 0 stay exclusive (`on_external`, `idle`'s
hart 0 branch).

**Who owns a thread's state** (the rule this and later stages follow):

| State | Its guard |
|---|---|
| `ST_RUNNING` | the hart running it: nobody else writes its `PCB_STATE` |
| `ST_READY` | `SCHED` |
| any state a later stage converts | that stage's lock (stage 4: `ST_CALL`/`ST_REPLY` with `PCB_PEER = q`, and `ST_RECEIVE`, under `L[q]`) |
| every other state | `K` exclusive |

A transition takes both guards (old and new), in the order of
section 7. `Proc::enter` writes `PCB_SINCE` and `PCB_T*` with the
state, so they follow the same guard; their readers (`proc`) are
exclusive.

**Pin.** None needed: a `ST_READY` record is not freed (freeing is
exclusive).

**Hazards this stage closes.** `pick` makes a record `ST_RUNNING` under
`SCHED`; from then this hart owns it. A thread made ready by an
exclusive path (`Proc::ready` everywhere today) needs no `SCHED`, by R1.
The idle hand-off ring (`resume` before giving `K`) moves to just
before the shared give: Q7.

**State dimensions.** Harts 1, 3, 6, hot-plug; run queue empty, one,
full; a hart idle when work arrives, all idle, the last one going idle
(stuck's upgrade); a sleeper due while picking (due's upgrade); a hart
asked to leave while another picks; timer and block on two harts at
the same tick.

**Test matrix.** The suite; `tests/test_harts.py`, the
deadlock/all-exited halts (`msg_done`, `msg_deadlock`) at 1 and 6 harts
(stuck's two answers); `tests/test_proc_times.py` (time counters under
concurrent shared holders); a load-average test still folding samples
(due's upgrade). Mutant: stuck answering from shared mode without the
"another hart is awake" test must power off early at 6 harts.

**Shared predicates.** `shared_ok(cause, sysno)`: one table, read by
`ktrap`'s guess and the dispatcher's check, and the only place a stage
adds a call. `needs_excl(p)`: the dispatcher's full check (`KILLED`,
`SIGNOTE`, `INTRS`), used by the dispatcher and by `resume`.

### Stage 4: IPC runs shared

**What becomes shared.** `call`, `receive`, `reply`, `copyin`/`copyout`
(their locked parts), `read`, `write`, `iocall` (`desc::io` then
`call`). Measured share of held time: `receive` 7 to 14%, `iocall` 5 to
12%, `reply` 7 to 10%, plus the copies' validation (MEASURED, section
1).

**Fine locks.** `L[x]`, one word in each record (`PCB_LOCK`), the
**endpoint lock of `x` as a server**. It guards `x`'s server words
(`CALLERS`, `CALL_LO`/`CALL_HI` or the calling set below, `TURN`,
`SERVES`, `RETRY`), its notices (`PENDING` and the flags) when written
by a shared path, `x`'s own `ST_RECEIVE`, and **the call state of every
thread whose `PCB_PEER` is `x`** while it is `ST_CALL` or `ST_REPLY`:
its `PCB_STATE`, `PCB_PEER`, `PCB_A0`..`A5`, `PCB_RESV`, `PCB_PINNED`.

**Per path, under `K` shared.**
- `call(p -> q)`: take `L[q]`. `q` alive and not `p` (stable: ending is
  exclusive). Write `p`'s `PCB_PEER`, then `ST_CALL`; count `p` in
  `q`'s callers; if `q` is `ST_RECEIVE`, set `RETRY`, take `SCHED`, make
  `q` ready, give `SCHED`. Give `L[q]`. Result `BLOCKED`.
- `receive(p)`: take `L[p]`; notices, then a caller; take it
  (`ST_REPLY`, copy its A2..A5) or enter `ST_RECEIVE`. Give `L[p]`.
- `reply(p, c)`: take `L[p]`; `holds(p, c)`; if `c` has reservations
  (`PCB_RESV`), **upgrade** (descriptors stay exclusive-written in this
  stage); write `c`'s A0..A3; take `SCHED`, make `c` ready; give both.
- `io`: reads the caller's descriptor without a lock (R2: its writers,
  `close`, `dup2`, `fdflags`, `give`, `reserve`, `fill`, `inherit`,
  `ended`, stay exclusive), rewrites the caller's own A regs, then
  `call`.
- copies: stage 1's locked parts under `L[p]` instead of `K`; the pin
  is under `L[p]` (it guards the client's call state), and
  `thread::end`, exclusive, reads it by R1.

**Before publishing, decide.** `syscall::blocks`'s signal check
(prerequisite 7) is gone from shared calls: `needs_excl` sends a caller
with `PCB_SIGNOTE` set to exclusive mode before the call starts, and
`SIGNOTE` cannot change while it is shared (R2). Likewise
`PCB_INTRS` for `receive`, whose `interrupted_caller` walks other
records.

**The scan reads records `L[p]` does not guard.** `first_caller` and
`callers_in` read the `PCB_STATE` and `PCB_PEER` of every record in
`CALL_LO..CALL_HI`, and a record entering `ST_CALL` to another server
writes `PCB_PEER` then `PCB_STATE` under that server's lock. Under the
weak model a reader could see the new state with the old peer and take
a call meant for someone else (REASONED). Two fixes:
- **Long-lived, recommended:** a server-owned calling set: `NPROC`
  trytes in each record, as `PCB_SIGNALS` is, set by `call` and cleared
  by `take` under `L[q]`; `receive` scans its own record from `TURN + 1`,
  wrapping, which keeps the round robin `tests/test_ipc.py` pins. It
  replaces `CALL_LO`/`CALL_HI`, `callers_in` and the fallback lap, and
  everything `receive` reads is then under `L[p]` or exclusive-written.
  Cost: 243 trytes a record, about three more pages of tables
  (REASONED; `pages::init` must be re-checked against the smallest RAM
  the tests boot with).
- **Quick:** keep the scan, make `Proc::enter`'s `PCB_STATE` store a
  release (after `PCB_PEER`) and read state then peer with an acquire,
  in one function `calls(c, q)`. Leaves a scan that reads foreign
  records under a lock that does not guard them, which is the subtle
  part every later reader must re-derive. Q5.

**Pins.** A record named by a register is alive (ending is exclusive).
A held call is pinned by `L[p]` while the server works on it, and by
`PCB_PINNED` across the unlocked copy, as in stage 1.

**Ending mid-call.** Ending is exclusive and so runs between shared
sections, never inside one: a process cannot die or a server end while
a shared IPC path is touching its records (R1). The cases left are
stage 1's, unchanged.

**State dimensions.**
- Server: one thread; several threads receiving at once.
- Callers: none, one, several, a halted (stopped or held) one among
  them, more callers than harts.
- Notice waiting: none; IRQ; alarm; closed handle; notification;
  ending; INTR (forces exclusive).
- Caller has `SIGNOTE` set (forces exclusive) or not.
- Reply with reservations (upgrade) or without.
- Wake-up race: the server enters `ST_RECEIVE` as a call arrives, on
  two harts.
- Ending, exclusive, between: server ends with callers queued and
  held; caller's process ends while queued, while held, while pinned.
- Calling-set or scan: the caller's slot below, at and above the
  server's `TURN`, so the wrap is exercised.
- Harts 1, 3, 6.

**Test matrix.** `tests/test_ipc.py` (round robin, halted callers, the
notices' order) at 1 and 6 harts with `--threads`; httpd under
httpbench as the load test; a two-server ping-pong at 6 harts for the
lost wake-up (the call/receive race), run until a fixed count of
round trips with no stall. Mutants: `call` testing `ST_RECEIVE` before
taking `L[q]` must lose a wake-up (stall); `receive` taking a caller
whose peer is another server must be caught by a debug assert in
`take` (`holds` after the fact).

**Shared predicates.** `holds(p, c)` (stage 1); `calls(c, q)`: one
function for "c's call waits for q", used by `receive`, `ended`,
`unpark`, `Proc::ready` (today four inline copies, TRACED in `ipc.tst`
and `signal.tst`); the calling set's own `mark_calling`/`unmark_calling`
pair if that fix is chosen; `shared_ok`.

### Stage 5 and after: the rest, in measured order

Measure after stage 4 and take the largest exclusive share first.
REASONED candidates, with their locks:

| Path | Lock | Note |
|---|---|---|
| `futex` wait and wake | `L[space]` | the test-and-sleep and the wake are both under it; the waker's user store precedes its give of `L`, so a waiter that takes `L` after sees it (isa.md 5.5, acquire/release). `u32_is`/`word_is` use the no-grow lookup and upgrade on a missing page, since `user_at` may allocate |
| `notify`, `rouse` from shared paths | `L[x]` | notices are endpoint state |
| device interrupts (`devices::interrupts`, hart 0) | `L[driver]`, `POOL` lock | every network frame is one today: an exclusive drain per frame until moved |
| `send`, `recv` | `L[receiver]` | mailbox words |
| `sleep`, `alarm`, `due` | `SL`, a sleepers' lock | `next_wake` becomes lock-written: `resume` and `idle` then read it under `SL` or as one atomic pair |
| `puts`, `putc`, `conout`, kernel prints | `C`, the console lock | `log_pos`, the console's lines |

Stays exclusive (rare, and each touches many records): spawn and its
loader, exit, kill, wait, thread start and end, signals, jobs, creds,
names, descriptors' changes, `brk`, `window`, `info`, `proc`,
`hartinfo`, drivers' setup, shutdown.

## 7. Lock order

Take in this order, give in any; never take an earlier one while
holding a later one.

1. `K`, shared or exclusive (exclusive holders take nothing below).
2. `L[x]`; two at once (`pass`, if it is converted) by process number,
   lowest first.
3. `SCHED`.
4. Leaf locks, never two at once: `SL`, `C`, `POOL`, the page
   allocator if a shared path ever allocates.

A path that must wait for a wake-up on `K` (`wrs`) holds no fine lock
while it waits, so a hart holding `SCHED` never sleeps.

## 8. One function for each identifier two paths share

| Identifier | Produced by | Validated by | The one function |
|---|---|---|---|
| This hart's kernel stack | boot's stack page | `ktrap`, `retry`, panic paths | `kstack_of(hart)` |
| A system call's outcome | `syscall::run` | `kernel/syscall.s` | names in `include/layout.s` |
| Whether a trap may run shared | each stage's list | `ktrap` (guess), dispatcher, `resume` | `shared_ok(cause, sysno)` and `needs_excl(p)` |
| "p holds c's call" | `take` (ST_REPLY, PEER) | `client_of`, `give`, `reserve`, `fill`, `pass`, pin asserts | `holds(p, c)` |
| "c's call waits for q" | `call`, `pass` | `receive`'s walk, `ended`, `unpark`, `Proc::ready` | `calls(c, q)` (or the calling set) |
| A pin | stage 1's copy | `thread::end`, `space::free`'s assert | `pin`, `unpin`, `pinned` |
| Lock waits | every take | `PCB_TLOCK`, `hart_lock`, `ps -o lock`, `top` | one `count_wait(ticks)` |
| A hold's reason and lock | every take | the probe's dump | the probe's tag table |

## 9. Measuring each stage

Run on coruscant by the author; nothing here was run there.

**Every stage.**
- `tools/httpbench.py`, `small` (8 clients, 10 s) and `big4` (4
  clients, 5 s), `--threads --harts N --device-latency none` for N = 1,
  3, 6, seed 340, 7 rounds, passes main, branch, main again, plus the
  unchanged detrytus control build: the method of #422.
- The hold probe rebased on the branch (per-hart tables, lock index):
  for each lock and mode, holds, ticks held, mean and longest hold,
  ticks waited; and **lock busy** (share of the window some hart holds
  it) for `K` exclusive, `K` shared (any reader), each `L[x]` of ipd,
  netd and httpd, and `SCHED`. Report held ticks per request as in
  #234's tables, so stages compare.
- `ps -o pid,name,time,sys,lock` for ipd's main thread, netd and the
  httpd workers around the window (PI_SYS, PI_LOCK); `top`'s `lk` in a
  separate run, since `top` costs throughput (#234).
- 1-hart cost: `make benchmark`'s step count before and after
  (deterministic), and httpbench at 1 hart, which should not move
  outside the passes' spread.

**What each stage should show** (REASONED expectations; a result
outside them is a finding, not noise):

| Stage | Expect | Falsified by |
|---|---|---|
| 0 | no change at any hart count beyond the passes' spread | any throughput change, or a stack overrun |
| 1 | `copyin`/`copyout` held ticks per request fall to their validation and unpin (a few ticks a hold); lock busy on big4 falls by roughly the copies' 47 to 55% share less what the two extra holds cost; big4 at 6 harts no longer below 3 harts | copy held ticks not falling, or more holds per request than the copies add |
| 2 | a small 1-hart step cost (the nine-flag drain), throughput flat | more than about 2% at 1 hart (Q8) |
| 3 | `K` exclusive busy falls by the scheduler and idle share; idle holds per request no longer grow with harts | exclusive drains per request high: then hart 0's interrupts must move sooner |
| 4 | ipd's PI_LOCK at 6 harts falls well below its 27 to 29%; `L[ipd]` busy becomes the new ceiling of ipd's rate | `K` exclusive still busy above half: an exclusive path is hot that the hold table names |

The exclusive drains per request, from stage 2's probe on, are the
number to watch: every exclusive take waits for every shared holder.
If hart 0's device interrupts (one per frame) dominate them, they move
to `L[driver]` before stage 4's other paths.

## 10. Open questions for the author

- **Q1.** The reader/writer `K` with fine locks under shared mode, as
  the route, against fine locks everywhere with no `K` (one large
  change, every cold path converted at once). Recommended: the former.
- **Q2.** The size at which a copy goes unlocked. Proposed: measure
  copy hold length against size on stage 1's branch and set it where an
  unlocked copy (two holds) beats a locked one; a page is the first
  guess.
- **Q3.** Kernel stacks: one boot page of nine 2187-tryte stacks
  (recommended), or nine smaller ones in the data page (about 17,800
  trytes free, measured). The deepest call is not measured: a guard
  word at each stack's bottom, checked in debug builds, would measure
  it.
- **Q4.** Whether PI_LOCK and HI_LOCK go on meaning all lock waits
  (recommended: the sum of every lock and mode, with the probe
  splitting them), or only `K`.
- **Q5.** Stage 4's scan: the calling set (long-lived, recommended)
  or ordered loads on the existing scan (quick).
- **Q6.** A debug-only hold point inside the unlocked copy that a test
  can release, so "killed mid-copy" is tested every run rather than by
  chance. Recommended.
- **Q7.** Where the idle hand-off ring goes once the give is shared:
  before the shared give in `resume` (as the fix does with one lock),
  and whether stage 1's mid-call give rings.
- **Q8.** Stage 2 alone, or merged into stage 3.
- **Q9.** Whether `pass` joins stage 4 (two `L` locks, by number) or
  stays exclusive (rare: the console's hand-off).

## 11. The riskiest assumption

That the emulator shows ordering bugs. Every new rule here (the reader
and writer flags, stage 4's state-then-peer reads, the futex
hand-over) is argued from detrytus's weak memory model (isa.md 5.5),
but the tests run on the emulator, and isa.md says sequential
consistency is one legal outcome: an emulator running harts with no
store buffering conforms. If `--threads` on coruscant's x86 host gives
total store order or stronger, a missing `.aq`, `.rl` or fence passes
every test and fails only on a weaker implementation. REASONED, not
checked: whether detrytus has, or could have, a mode that reorders
stores within isa.md's rules. If it has none, each ordering argument in
this spec needs review by someone other than its author, as the only
guard.

The second risk is R2 itself: it holds only while the write sets in
section 3 stay true. A later change that makes one writer shared
without noticing the shared readers that relied on R2 breaks them
silently. Each stage's PR updates section 3's tables as part of its
change, and its review checks every field the stage newly writes from
shared code against every shared reader.
