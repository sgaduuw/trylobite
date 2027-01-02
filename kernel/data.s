# Kernel data, from the bottom of its page. The stacks have a page of their own.

        .section kdata, P_KDATA * PAGE - 9840, P_KDATA * PAGE - 9840 - KOFF
        # First: an .assert is checked where it stands, kdata_end (after
        # the Rust part's data, include/kernel.s) being known from the first
        # pass, so data that has outgrown its page says so here, ahead of
        # the "assembled twice" its last trytes would give on the code's.
        .assert kdata_end <= kdata_top, "kernel data has outgrown its page: shrink the process table (NPROC)"

# The small globals come first and the process table after them, so that
# gp, 363 trytes above the first, reaches all of them and the table's start
# with a compressed instruction (c.lagp, c.lwgp, c.swgp reach +-363).
ticks:  .word 0                        # timer interrupts taken
        .equ  kgp, ticks + 363
free_head:  .word 0                    # first free page, or 0 for none
free_count: .word 0                    # how many pages are free
fresh_page: .word 0                    # the first page never handed out
ram_pages:  .word 0                    # pages of RAM the kernel uses (pages.tst)
next_slot:  .word 0                    # where spawn starts looking (set at boot)
nprog:      .word NPROG                # program images this build loaded
log_base:   .word 0                    # the log page's first tryte, through the
                                       # direct map; 0 until boot gives it one
log_pos:    .word 0                    # code points ever printed (console.s)
sleepers:   .word 0                    # 1 while a process may sleep or have an alarm set
next_wake:  .word 0                    # ... and the earliest time one waits for,
next_wakeh: .word 0                    # low word and high (TIMEH_TICKS)
clock_secs: .word 0                    # the time of day's offset from the real-time
clock_us:   .word 0                    # clock: seconds, then 0..999,999 µs (SYS_STEPCLOCK)

copy_hold: .word 0                     # ipc.tst, copy_call: 0 but in tests
call_hold: .word 0                     # ipc.tst, start_call: 0 but in tests
take_hold: .word 0                     # ipc.tst, receive: 0 but in tests
intr_hold: .word 0                     # ipc.tst, interrupted_caller: 0 but in tests
clear_hold: .word 0                    # ipc.tst, interrupted_caller: 0 but in tests
info_hold: .word 0                     # procinfo.tst, so_far: 0 but in tests
pick_hold: .word 0                     # sched.s, pick: ticks, 0 but in tests
alarm_hold: .word 0                    # sched.tst, wake_sleepers: ticks, 0 but in tests
down_hold: .word 0                     # sched.tst, wake_sleepers: ticks, 0 but in tests
futex_hold: .word 0                    # thread.tst, futex: ticks, 0 but in tests
recv_hold: .word 0                     # ipc.tst, recv: ticks, 0 but in tests
proc_hold: .word 0                     # procinfo.tst, info: ticks, 0 but in tests
sleep_hold: .word 0                    # procinfo.tst, sleep: ticks, 0 but in tests
grow_hold: .word 0                     # space.tst, window, brk, grow_stack: ticks, 0 but in tests
start_hold: .word 0                    # thread.tst, start: ticks, 0 but in tests
give_hold: .word 0                     # desc.tst, gives: ticks, 0 but in tests
pass_hold: .word 0                     # ipc.tst, pass: ticks, 0 but in tests
env_hold: .word 0                      # spawn.tst, spawn: ticks, 0 but in tests
exit_hold: .word 0                     # syscall.tst, exit: ticks, 0 but in tests
free_calls:                            # 1 for a call that runs without K, by
        .word 0, 1, 1, 1, 1, 1, 0, 1, 1 # its number, 0 to SYS_CONOUT (syscall.s,
        .word 1, 1, 1, 1, 1, 1, 1, 1, 1 # kfree_call; syscall.tst checks it):
        .word 1, 1, 1, 1, 1, 1, 1, 1, 1 # design 7, C1, C3, C4a to C4c3. Each
        .word 1, 1, 1, 1, 1, 1, 1, 1, 1 # takes the locks of what it touches.
        .word 1, 1, 1, 1, 1, 1, 1, 1, 1 # One word a call, as every trap looks:
        .word 1, 1, 1, 1, 1, 1, 1, 1, 1 # a walk of the calls cost one that
        .word 1, 1, 1, 1, 1, 1, 1, 1, 1 # keeps K 57 steps in 361 (MEASURED
        .word 1, 1, 1, 1, 1, 1, 1, 0   # 2026-12-30). syscall.tst's runs_free
                                       # names them. PUTC, PUTS and CONOUT
                                       # keep K: it alone keeps a line longer
                                       # than a hart's, or than a page, whole
                                       # beside another's (C4d)
ptry_fails: .word 0                    # kernel/lock.s, ptry: 0 but in tests
free_kills: .word 0                    # trap.s, ktrap's 8: free calls' endings, for tests
k_kills:    .word 0                    # trap.s, ktrap's 8: endings of calls that took K, for tests
exit_kills: .word 0                    # syscall.tst, exit: ends that came in exit_hold's window, for tests
gap_seen:   .word 0                    # ipc.tst, receive: notices it looked again for, for tests
late_leaves: .word 0                   # sched.s, idle: harts asked to go after pick looked, for tests
stale_alarms: .word 0                  # sched.tst, wake_sleepers: SIGALRMs whose slot had a new tenant, for tests
down_early: .word 0                    # down.tst, due: steps that found the stage's time not up, for tests
killed_sleeps: .word 0                 # signal.tst, interrupt_sleeper: sleeps found killed, for tests
proc_gone: .word 0                     # procinfo.tst, info: slots found free under their lock, for tests
pages_back: .word 0                    # space.tst, map: pages given back, another's entry first, for tests
start_refused: .word 0                 # thread.tst, start: threads refused an ending process, for tests
klock:  .word 0                        # the kernel lock, K: 0 while free, else the
                                       # hart holding it, from 1 (kernel/lock.s)
sched_lk:   .word 0                    # SCHED: the run queue, the sleepers' list,
                                       # sleepers and next_wake, the load averages,
                                       # idle_harts, nidle, nup and leaving
pages_lk:   .word 0                    # PAGES: free_head, free_count, fresh_page
clock_lk:   .word 0                    # CLOCK: clock_secs, clock_us, booted
con_lk:     .word 0                    # C: the console, log_pos and the log page
                                       # (log_base is boot's, before any other hart)
proc_lk:    .word 0                    # PROC: the process tree, ending,
                                       # signals (proc.tst, lock_proc)
names_lk:   .word 0                    # NAMES: names
dev_lk:     .word 0                    # DEV: irq_armed, drivers, the entropy pool
idle_harts: .words NHART               # 1: the hart waits for work, by index
nidle:  .word 0                        # how many idle_harts entries are 1
nup:    .word 1                        # harts serving the kernel, hart 0 from
                                       # boot: those of them not idle are awake
leaving: .words NHART                  # 1: the platform asked the hart to go

irq_armed: .word 0                     # sources armed by their drivers
drivers: .words NSRC                   # each source's driver's record, 0 for
                                       # none (devices.tst)

# The process table and what goes with it are too big for this page:
# pages.tst takes pages for them at boot, one after another, and
# these say where, through the direct map.
procs_at:  .word 0                     # the process table, NPROC records
epochs_at: .word 0                     # NPROC words: tenants each slot has had
                                       # (see resume)
seen_at:   .word 0                     # NHART * NPROC words: the epoch each
                                       # hart last flushed, by slot
sleep_at:  .word 0                     # NPROC words: the sleepers' list, the
                                       # processes that sleep or have an alarm
                                       # (sched.tst), nsleep of them
nsleep:    .word 0
run_at:    .word 0                     # NPROC words: the run queue, a ring of
                                       # the ready, oldest first (sched.tst),
run_head:  .word 0                     # its oldest's index
nrun:      .word 0                     # and how many it holds

# What each hart did with its time, for hartinfo (info.tst), by index.
hart_started: .words NHART             # the time when the kernel started it,
hart_startedh: .words NHART            # low word and high
hart_user:  .words NHART               # ticks it ran processes (ktrap adds them)
hart_idle:  .words NHART               # ticks it waited for work (idle)
hart_lock:  .words NHART               # ticks it waited for the kernel's locks
                                       # (lfold adds them, kernel/lock.s)
hart_ran:   .words NHART               # the time it last resumed a process, 0
                                       # while in the kernel (resume, ktrap)
# The PCB_T word of each state, ST_LOADING (-13) to ST_RUNNING (2), offset
# into the record: Proc::enter adds a stretch to the one of the state it
# leaves with one load (proc.tst, time_word).
        .assert ST_LOADING == -13, "state_word: the states moved"
        .assert ST_RUNNING == 2, "state_word: the states moved"
state_word: .word PCB_TOTHER           # ST_LOADING
            .word PCB_TOTHER           # ST_STOPPED
            .word PCB_TOTHER           # ST_SLEEP
            .word PCB_TIDLE            # ST_LOOKUP
            .word PCB_TIDLE            # ST_RECEIVE
            .word PCB_TCALL            # ST_REPLY
            .word PCB_TCALL            # ST_CALL
            .word PCB_TOTHER           # ST_DYING
            .word PCB_TFUTEX           # ST_JOIN
            .word PCB_TFUTEX           # ST_FUTEX
            .word PCB_TOTHER           # ST_ZOMBIE
            .word PCB_TOTHER           # ST_WAIT
            .word PCB_TIDLE            # ST_RECV
            .word PCB_TOTHER           # ST_EXITED
            .word PCB_TREADY           # ST_READY
            .word PCB_TRUN             # ST_RUNNING
hart_left:  .words NHART               # when it last trapped from user mode
                                       # (ktrap; hart_ran at resume, later once
                                       # the stretch ended): of the process's
                                       # stretch too, while hart_ran is not 0
hart_seen:  .words NHART               # how far a look counted that stretch
                                       # (info.tst, user_end); ktrap counts it
                                       # at least so far
hart_waits: .words NHART               # the time it began to wait for work, 0
                                       # while not idle (kernel/sched.s)
hart_woke:  .words NHART               # the time its wfi ended, 0 until then:
                                       # its idle ends there (hartinfo)
hart_dozed: .words NHART               # how far a look counted its idle
                                       # (info.tst, idle_end); idle counts it
                                       # at least so far
booted:     .word 0                    # the real-time clock at boot, Unix seconds
hart_seq:   .words NHART               # H[h]: hart h's sequence count, around
                                       # its hart_ words but hart_left, hart_woke
                                       # and the floors (kernel/lock.s)
lock_held:  .words NHART               # the ranks of the locks it holds, summed
lock_plast: .words NHART               # the P it took last, while it holds
                                       # any (ptake, checks only)
lock_owed:  .words NHART               # ticks it waited for locks, not yet in
                                       # hart_lock (lfold)
con_n:      .words NHART               # code points in its line, con_buf's
con_save:   .words 9 * NHART           # kout's registers while it flushes
con_buf:    .words CON_LINE * NHART    # each hart's line, until a newline: code
                                       # points, which a tryte may not hold
load_avg:   .words 3                   # load averages, LOAD_ONE a process (sched.tst)
next_load:  .word 0                    # when the next sample is due, low word
next_loadh: .word 0                    # and high
down:       .word 0                    # 0, or how far shutting down has come once
                                       # init has died (down.tst),
down_at:    .word 0                    # and when it goes on at the latest, low word
down_ath:   .word 0                    # and high

names:  .words NSRV * SRV / 3          # server names (tryst/kernel/names.tst)

        .equ  kdata_top, P_KDATA * PAGE + 9842 - KOFF   # the next page's first tryte:
                                       # data may reach the one below it

kversion:     .string "0.1.0"         # pyproject.toml's version (tests/test_boot.py)
msg_done:     .string "trylobite: all processes exited after "
msg_ticks:    .string " timer interrupts\n"
msg_deadlock: .string "trylobite: deadlock, every process is waiting\n"
msg_panic:    .string "trylobite: panic, trap in the kernel, cause "
msg_noinit:   .string "trylobite: cannot start init\n"
msg_rpanic:   .string "trylobite: panic in the kernel's Rust\n"
msg_tpanic:   .string "trylobite: panic in the kernel: "
msg_lockorder: .string "trylobite: panic, a hart took a lock out of order\n"
msg_usertable: .string "trylobite: panic, a system call ran on a process's page table\n"
msg_lockkept: .string "trylobite: panic, a hart gave the kernel lock while it held another\n"
msg_locknot:  .string "trylobite: panic, a hart gave a lock it does not hold\n"
msg_conline:  .string "trylobite: panic, a kernel line was pending under a driver's output\n"
msg_seqopen:  .string "trylobite: panic, a hart misused a counters window\n"
msg_hart:     .string "trylobite: hart "
msg_none:     .string ""
msg_left:     .string " left\n"

# The kernel stacks: page P_KSTACK, through the direct map, cut in nine, hart
# -HART_MAX's lowest. Each grows down from its top, kstack_mid + 2187 * hart;
# trykern.s and kernel-tryst.s's deepest chain of calls must fit in one
# (tools/kernel.py checks it at build time), and interrupts are off in the
# kernel, so nothing nests on a hart's stack. One a hart, so a hart can use
# its own before it holds any lock (#234).
        .equ  KSTACK_ROOM, 2187        # trytes a hart: 3^7, so shi by 7 finds it
        .assert NHART * KSTACK_ROOM == PAGE, "the kernel stacks fill exactly one page, one a hart"
        .equ  kstack_mid, P_KSTACK * PAGE - 9840 + (HART_MAX + 1) * KSTACK_ROOM + DMAP
                                       # hart 0's top, as kdata_top is the data page's
