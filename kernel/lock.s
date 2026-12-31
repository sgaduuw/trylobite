# The kernel's locks (#234). K, the kernel lock, is taken once a trap has
# saved the process's registers and given back just before returning to a
# process, so only one hart at a time runs the kernel code that takes it.
# The calls in free_calls (kernel/data.s) run without it, and take it only
# when killed (phase C1, trap.s). The finer locks were
# added under it, one subsystem at a time, each taken at every writer of
# what it guards as if K were gone (docs/superpowers/specs/2026-12-26-
# kernel-lock-split-design.md, phase B): PROC, NAMES, DEV, SCHED and the
# leaves, PAGES, CLOCK and C (kernel/data.s says what each guards); D and
# F, words in each process's record (PCB_DLOCK, desc.tst; PCB_FLOCK,
# thread.tst's futex); and P, a word in
# each record (PCB_LOCK), with its own routines below; H[h] is a sequence
# count, below.
#
# A lock word says which hart holds it, its tables entry plus one (1 to
# NHART), or 0 when free, so a hart that gives a lock another holds
# panics rather than letting two run. In a build with checks (KCHECKS,
# tools/kernel.py --checks, as the Tryst's debug asserts), each hart also
# sums the ranks of the locks it holds in lock_held (LOCK_*, include/
# layout.s), and taking one while it holds one of the same rank or a later
# one panics: the order of section 6 of the design, its only check against
# deadlock. A second take of a lock the hart holds is out of order too,
# with checks or without. The checks on the routines every trap runs are
# each a prefix, NAME_c, that falls into NAME_f, and kernel/checks.s says
# which one a call reaches. Each hart has its own kernel stack
# (kernel/data.s): none is shared.

        .compress
# ltake: wait until this hart holds the lock at t0, of rank t1 (LOCK_*).
# While another hart holds it, this one sleeps in wrs on the reserved lock
# word instead of spinning; the holder's store in lgive breaks the
# reservation and wakes it. A release between the lr and the wrs has
# broken the reservation already, so wrs returns at once and no wake-up is
# lost.
#
# sie is cleared while waiting, from the first time it finds the lock
# held, and only then: a pending enabled interrupt ends a wrs,
# and a hart entering on a timer trap has its timer pending until
# on_timer moves stimecmp on. Interrupts are off in the kernel anyway, so
# sie only decides what ends a wait.
#
# A take that finds the lock free reads no clock. One that has to wait
# adds the ticks it waited to this hart's lock_owed, which lfold moves to
# hart_lock (hartinfo's HI_LOCK) and the thread's PCB_TLOCK, and leaves
# them in t1: 0 if it did not wait, as the sc that took it left it. tp
# must be the hart's number, as it is at every call. Clobbers t0..t4.
ltake_c:                               # with checks (kernel/checks.s): the order
        addi  t4, tp, HART_MAX
        shi   t4, t4, 1                # t4: its entry in the hart tables
        la    t2, lock_held
        add   t2, t2, t4
        lw    t3, 0(t2)
        bge   t3, t1, lock_order       # it holds this rank or a later one
        add   t3, t3, t1
        sw    t3, 0(t2)                # only this hart reads it
ltake_f:
        li    t3, 0                    # t3: when it began to wait, 0 if not
        addi  t4, tp, HART_MAX + 1     # t4: this hart, as the word says it
1:      lr    t1, (t0)
        beqz  t1, 2f
        beq   t1, t4, lock_order       # ours already: waiting would never end
        bnez  t3, 3f
        li    t1, 0                    # the first time it finds it held:
        csrrw t2, sie, t1              # (csrw from zero would only read)
        csrr  t3, time
3:      wrs   zero                     # held: sleep until it is written
        j     1b
2:      sc.aq t1, t4, (t0)             # 0: ours
        bnez  t1, 1b
        beqz  t3, 4f
        csrw  sie, t2
        csrr  t1, time
        sub   t1, t1, t3               # the ticks it waited
        addi  t4, tp, HART_MAX
        shi   t4, t4, 1
        la    t2, lock_owed
        add   t2, t2, t4
        lw    t4, 0(t2)
        add   t4, t4, t1
        sw    t4, 0(t2)
4:      ret

# lgive: let the lock at t0, of rank t1, go; this hart must hold it.
# Clobbers t0..t2 (t1 only with checks).
lgive_c:                               # with checks: the rank off its sum,
        sub   t1, zero, t1             # first, as a give of a lock it does
        la    t2, lock_held + 3 * HART_MAX # not hold panics anyway; amoadd as
        add   t2, t2, tp               # no register is left for a load
        add   t2, t2, tp               # (its entry: 3 (tp + HART_MAX))
        add   t2, t2, tp
        amoadd zero, t1, (t2)          # only this hart reads it
lgive_f:
        lw    t2, 0(t0)
        sub   t2, t2, tp
        addi  t2, t2, -HART_MAX - 1
        bnez  t2, lock_not_ours
        amoswap.rl zero, zero, (t0)
        ret

# ptake, pgive: a P, a process record's lock (LOCK_P) at t0, as ltake and
# lgive. A hart may hold several, up to four, but takes them in rising
# address order, lowest process first (design section 6): with checks, a
# take below the last P it took while it still holds one is out of order,
# as is a take while it holds four or a lock of a later rank. P's two
# trits in lock_held count the Ps it holds, as the earlier ranks' own two
# trits each, -4 to 4, keep their sum from carrying into them. Giving one
# leaves lock_plast as it was, so a take after that has to be above the
# highest taken, a stricter rule than the design's but the only one a
# word can check: a walk over the table (ipc::ended, names::wake_lookups)
# holds none from one record to the next. Clobbers as ltake, lgive.
ptake_c:                               # with checks: the order
        addi  t4, tp, HART_MAX
        shi   t4, t4, 1                # t4: its entry in the hart tables
        la    t2, lock_held
        add   t2, t2, t4
        lw    t3, 0(t2)
        li    t1, 4 * LOCK_P
        bge   t3, t1, lock_order       # four Ps, or a later rank
        li    t1, LOCK_P
        add   t1, t3, t1
        sw    t1, 0(t2)                # only this hart reads it
        la    t2, lock_plast
        add   t2, t2, t4
        tex   t3, t3, 12, 2            # the Ps it holds already
        beqz  t3, 1f
        lw    t3, 0(t2)
        bge   t3, t0, lock_order       # not above the last it took
1:      sw    t0, 0(t2)
        j     ltake_f
pgive_c:
        li    t1, LOCK_P
        j     lgive_c

# ptry: take the P at a0 if it is free, without waiting, out of order or
# not (receive, design section 6): a0 1 if it did, 0 if another hart holds
# it. Ours already is a panic, as a take of it would be. Not on every
# trap's path, so one entry, checking as its build says. Clobbers t0..t4.
ptry:
        addi  t4, tp, HART_MAX + 1     # this hart, as the word says it
1:      lr    t1, (a0)
        bnez  t1, 3f
        sc.aq t1, t4, (a0)
        bnez  t1, 1b
        li    t1, KCHECKS
        beqz  t1, 2f
        la    t2, ptry_fails           # 0 but in tests: as many tries as it
        lw    t1, 0(t2)                # says find the P held, after taking
        blez  t1, 5f                   # it, so that receive's way round
        addi  t1, t1, -1               # runs (ipc.tst)
        sw    t1, 0(t2)
        amoswap.rl zero, zero, (a0)
        li    a0, 0
        ret
5:      addi  t4, tp, HART_MAX
        shi   t4, t4, 1
        la    t2, lock_held
        add   t2, t2, t4
        lw    t3, 0(t2)
        li    t1, 4 * LOCK_P
        bge   t3, t1, lock_order       # as ptake's: never more than four
        li    t1, LOCK_P
        add   t1, t3, t1
        sw    t1, 0(t2)
        la    t2, lock_plast           # the highest it holds, as a take
        add   t2, t2, t4               # after this must be above it
        tex   t3, t3, 12, 2
        beqz  t3, 4f                   # it held none: this one
        lw    t3, 0(t2)
        bge   t3, a0, 2f
4:      sw    a0, 0(t2)
2:      li    a0, 1
        ret
3:      beq   t1, t4, lock_order       # ours already
        li    a0, 0
        ret

# klock_take, klock_give: K. As ltake and lgive. With checks, a give of K
# while it holds any other lock panics: it gives K to run a process, to
# idle or to run a call without it (retry), and a lock it kept, a P above
# all, would be held by a hart in neither, so the next to take it would
# wait for ever.
klock_take:
        la    t0, klock
        li    t1, LOCK_K
        j     ltake
klock_give_c:
        addi  t2, tp, HART_MAX
        shi   t2, t2, 1
        la    t1, lock_held
        add   t1, t1, t2
        lw    t1, 0(t1)
        addi  t1, t1, -LOCK_K
        bgtz  t1, lock_kept            # (none at all: lgive says it is not ours)
klock_give_f:
        la    t0, klock
        li    t1, LOCK_K
        j     lgive

# H[h] is no lock but a sequence count, hart_seq (design section 5.5):
# only hart h writes its counters and its thread's run-time words, inside
# a window, and a reader on another hart reads them between two looks at
# the count and starts again if it changed. Its low trit says which: 0
# closed, + open. Opening adds 1 and closing 2, so every window changes
# the value, and as 3^27 is a multiple of 3 the low trit survives the
# word's wrap (a sign or a parity would not: the review of a98b1a4).
#
# hopen, hclose: this hart's window, around its writes, t5 its entry in
# the hart tables, which each caller computes once for its window
# (ktrap, resume, retry, idle, krelock, kfold). None nests, and none
# calls a reader.
# The open count is ordered before the window's reads and writes (fence
# w, rw: ktrap's and idle's reads of a floor must not take a value from
# before it, design section 5.5), and the writes before the closed
# count. kopen(k) and kclose(k) are the same for hart k's window, for
# the kernel's Tryst (harts::start, for a hart it starts, which is
# stopped), with the device fences of isa.md 5.6 around the hart's
# HC_STATE read and HC_CONTROL start. Clobbers t0, t1 (kopen and kclose
# t5, kclose t3).
kopen:
        fence i, rw                    # after the read that found it stopped
        shi   t5, a0, 1
        j     hopen
hopen_c:                               # with checks: not open already, as
        la    t1, hart_seq             # windows do not nest
        add   t0, t1, t5
        lw    t1, 0(t0)
        tex   t1, t1, 0, 1
        bnez  t1, seq_open
hopen_f:
        la    t1, hart_seq
        add   t0, t1, t5
        lw    t1, 0(t0)
        addi  t1, t1, 1
        sw    t1, 0(t0)
        fence w, rw
        ret
kclose:
        mv    t3, ra                   # hclose clobbers t0, t1 only
        shi   t5, a0, 1
        call  hclose
        fence w, o                     # before the HC_CONTROL that starts it
        jalr  zero, 0(t3)
hclose_c:                              # with checks: open
        la    t1, hart_seq
        add   t0, t1, t5
        lw    t1, 0(t0)
        tex   t1, t1, 0, 1
        addi  t1, t1, -1
        bnez  t1, seq_open
hclose_f:
        fence w, w
        la    t1, hart_seq
        add   t0, t1, t5
        lw    t1, 0(t0)
        addi  t1, t1, 2
        sw    t1, 0(t0)
        ret

# For the kernel's Tryst (tryst/kernel/lock.tst), a reader of hart k's
# words (its entry in the hart tables, k = hart + HART_MAX):
# seq_begin(k): its count once no window is open, before the reads that
# follow. A window is a few instructions with no wait in it, so it spins
# (proc and hartinfo read without K since C4a, and meet open ones).
# A hart never reads its own words in its own window (checked).
# seq_same(k, s): 1 if the count is still s, after the reads before it.
# floor_raise(at, now): the word at `at` raised to later(it, now), as one
# step (readers race each other, and the hart's reset breaks the sc),
# then ordered before the reads that follow; what it is now.
seq_begin:
        shi   a0, a0, 1
        la    t0, hart_seq
        add   t0, t0, a0
        li    t1, KCHECKS
        beqz  t1, 1f
        addi  t1, tp, HART_MAX
        shi   t1, t1, 1
        bne   t1, a0, 1f
        lw    t1, 0(t0)
        tex   t1, t1, 0, 1
        bnez  t1, seq_open             # its own: it would never close
1:      lw    a0, 0(t0)
        tex   t1, a0, 0, 1
        bnez  t1, 1b
        fence r, r
        ret
seq_same:
        fence r, r
        shi   a0, a0, 1
        la    t0, hart_seq
        add   t0, t0, a0
        lw    t0, 0(t0)
        sub   t0, t0, a1
        li    a0, 1
        beqz  t0, 1f
        li    a0, 0
1:      ret
floor_raise:
1:      lr    t0, (a0)
        mv    t2, t0
        sub   t1, a1, t0               # later, right across the wrap
        blez  t1, 2f
        mv    t2, a1
2:      sc    t1, t2, (a0)
        bnez  t1, 1b
        fence w, r                     # the floor, then what the hart did
        mv    a0, t2
        ret

# lfold: move the ticks this hart waited for locks (lock_owed) to its
# hart_lock and, with t2 a thread's record and not 0, to the thread's
# PCB_TLOCK. In this hart's window (hopen), t5 its entry as there. ktrap
# folds into the thread that
# trapped, resume into the one it runs, idle and a starting hart
# (ksecondary) into none.
# A call that blocks has what it waited after ktrap's fold folded into
# it as it leaves ST_RUNNING (kfold, from Proc::enter), and pick folds
# what the hart waited since into the hart alone (kfold(0)); resume's
# fold keeps a call's waits that did not block, and wake_one's and
# kflush's.
# A build with checks panics on a fold into a thread whose PCB_HART is not
# this hart: proc validates the thread's words against that hart's count
# (design section 5.5), so a fold elsewhere would pass it torn. Not met:
# kfold folds only into a thread whose PCB_HART is this hart. Clobbers
# t0, t1, t3, t4.
lfold_c:                               # with checks: this hart's thread
        beqz  t2, lfold_f
        lw    t0, PCB_HART(t2)
        bne   t0, tp, seq_open
lfold_f:
        la    t1, lock_owed
        add   t1, t1, t5
        lw    t3, 0(t1)
        beqz  t3, 1f
        sw    zero, 0(t1)
        la    t1, hart_lock
        add   t1, t1, t5
        lw    t4, 0(t1)
        add   t4, t4, t3
        sw    t4, 0(t1)
        beqz  t2, 1f
        lw    t4, PCB_TLOCK(t2)
        add   t4, t4, t3
        sw    t4, PCB_TLOCK(t2)
1:      ret

# For the kernel's Tryst (tryst/kernel/lock.tst): ltake_a and lgive_a are
# ltake and lgive with the lock in a0 and its rank in a1; lheld is 1 if
# this hart holds the lock at a0, else 0. None takes a frame: each jumps
# to a routine that returns to its caller.
ltake_a:
        mv    t0, a0
        mv    t1, a1
        j     ltake
lgive_a:
        mv    t0, a0
        mv    t1, a1
        j     lgive
lheld:
        lw    t0, 0(a0)
        sub   t0, t0, tp
        addi  t0, t0, -HART_MAX - 1
        li    a0, 1
        beqz  t0, 1f
        li    a0, 0
1:      ret

# ksched_take, ksched_give: SCHED, for the kernel's Tryst (sched::take
# and give), with the lock and its rank built in: one call from Tryst to
# ltake, as lock::take would be one more, and ltake_a's moves (B4a).
ksched_take:
        la    t0, sched_lk
        li    t1, LOCK_SCHED
        j     ltake
ksched_give:
        la    t0, sched_lk
        li    t1, LOCK_SCHED
        j     lgive

# kptake, kpgive: P, the lock of the record at a0 (PCB_LOCK), for the
# kernel's Tryst (Proc::lock and unlock), as ksched_take; try_lock calls
# ptry itself, which takes its lock in a0.
kptake:
        addi  t0, a0, PCB_LOCK
        j     ptake
kpgive:
        addi  t0, a0, PCB_LOCK
        j     pgive

# krelock(thread): K taken, and what it waited folded into the thread's
# PCB_TLOCK: a call that ran without it (trap.s, retry); or with 0 into
# none, the hart's alone: a starting hart (ksecondary), hart 0's device
# work (idle), ktrap's and resume's kill exits, on_signal (trap.s).
krelock:
        mv    a1, ra
        call  klock_take
        addi  t5, tp, HART_MAX
        shi   t5, t5, 1
        call  hopen
        mv    t2, a0
        call  lfold
        call  hclose
        mv    ra, a1
        ret

# kfold(thread): if the thread at a0 runs on this hart, what the hart
# waited for locks since its last fold goes to its PCB_TLOCK now
# (Proc::enter, as it leaves ST_RUNNING), not to the next thread resume
# folds into: a call that blocks keeps its own waits, inside its kernel
# time (PI_LOCK never past PI_SYS). With a0 0, to the hart's alone: pick
# folds so, after it takes a ready thread's record, all the hart waited
# since the last fold (the blocked call's tail, due's, pick's SCHED and
# the record), none of it the picked thread's, which is not in the kernel
# then. C4a's proc, without K, holds a record a while that the pick of it
# waits for, so these waits stopped being a few ticks (lfold's note;
# tests/test_proc_times.py). "Runs on this hart" is ST_RUNNING and
# PCB_HART this hart: a thread another hart has picked is ST_RUNNING with
# PCB_HART still its old hart until resume, so a caller enters only self
# while it runs, or a thread that is not ST_RUNNING. Nothing owed (the
# common case, and always at one hart), no window: only this hart touches
# its lock_owed (ltake adds, lfold empties, kfold looks), with interrupts
# off in the kernel.
kfold:
        addi  t5, tp, HART_MAX
        shi   t5, t5, 1
        la    t1, lock_owed
        add   t1, t1, t5
        lw    t1, 0(t1)
        beqz  t1, 1f
        beqz  a0, 2f
        lw    t0, PCB_STATE(a0)
        li    t1, ST_RUNNING
        bne   t0, t1, 1f
        lw    t0, PCB_HART(a0)
        bne   t0, tp, 1f
2:      mv    a1, ra
        call  hopen
        mv    t2, a0
        call  lfold
        call  hclose
        mv    ra, a1
1:      ret

# khold(at): wait as many steps as the word at a0 says, 0 but in tests, so
# that another hart may act in a window (copy_hold, call_hold, take_hold,
# intr_hold, clear_hold, info_hold: kernel/data.s).
khold:
        lw    t0, 0(a0)
1:      blez  t0, 2f
        addi  t0, t0, -1
        j     1b
2:      ret

# khold_ticks(at): wait as many ticks as the word at a0 says, 0 but in
# tests (pick_hold, alarm_hold, down_hold): a window that has to outlast
# work on other harts or a slice, which steps do not measure (MEASURED
# 2026-12-31: a step of khold's cost under 3 ticks with one other hart
# busy, some 16 with two). The clock's low word: tests run far below its
# wrap.
khold_ticks:
        lw    t0, 0(a0)
        blez  t0, 2f
        csrr  t1, time
        add   t0, t0, t1
1:      csrr  t1, time
        blt   t1, t0, 1b
2:      ret

# kcount(at): add 1 to the word at a0, a count for tests (gap_seen,
# kernel/data.s). Not atomic: a count one hart makes in a test.
kcount:
        lw    t0, 0(a0)
        addi  t0, t0, 1
        sw    t0, 0(a0)
        ret

# A take out of order, a give of a lock it does not hold, or of K while
# it holds another, a driver's
# output with a kernel line pending (kconout), or a window misused: a
# kernel bug,
# so say which and power off, as a panic does (kernel/rt.s). Straight to
# the console: the hart may hold C, which a line's flush would take.
lock_order:
        la    a0, msg_lockorder
        j     1f
lock_not_ours:
        la    a0, msg_locknot
        j     1f
lock_kept:                             # klock_give, with checks
        la    a0, msg_lockkept
        j     1f
con_not_empty:                         # kernel/console.s, kconout
        la    a0, msg_conline
        j     1f
seq_open:                              # a window nested, unopened or read
        la    a0, msg_seqopen          # from inside by its own hart
1:      call  kputs_raw
        li    a0, 99
        j     halt
        .nocompress
