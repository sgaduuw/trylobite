# Kernel data, from the bottom of its page; the stack grows down from the top.

        .section kdata, P_KDATA * PAGE - 9840, P_KDATA * PAGE - 9840 - KOFF
        # First: an .assert is checked where it stands, kdata_end (after
        # the Rust part's data, include/kernel.s) being known from the first
        # pass, so data that has outgrown its page says so here, ahead of
        # the "assembled twice" its last trytes would give on the code's.
        .assert kdata_end + KSTACK_ROOM <= kstack_top, "kernel data runs into the kernel stack: shrink the process table (NPROC)"

# The small globals come first and the process table after them, so that
# gp, 363 trytes above the first, reaches all of them and the table's start
# with a compressed instruction (c.lagp, c.lwgp, c.swgp reach +-363).
ticks:  .word 0                        # timer interrupts taken
        .equ  kgp, ticks + 363
free_head:  .word 0                    # first free page, or 0 for none
free_count: .word 0                    # how many pages are free
fresh_page: .word 0                    # the first page never handed out
ram_pages:  .word 0                    # pages of RAM the kernel uses (rk_page_init)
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
nready:     .word 0                    # how many processes are ST_READY (rk_pick)

klock:  .word 0                        # the kernel lock: 1 while a hart holds it
idle_harts: .words NHART               # 1: the hart waits for work, by index
nidle:  .word 0                        # how many idle_harts entries are 1
leaving: .words NHART                  # 1: the platform asked the hart to go

irq_armed: .word 0                     # sources armed by their drivers
drivers: .words NSRC                   # each source's driver's record, 0 for
                                       # none (devices.rs)

# The process table and what goes with it are too big for this page:
# rk_page_init takes pages for them at boot, one after another, and
# these say where, through the direct map.
procs_at:  .word 0                     # the process table, NPROC records
epochs_at: .word 0                     # NPROC words: tenants each slot has had
                                       # (see resume)
seen_at:   .word 0                     # NHART * NPROC words: the epoch each
                                       # hart last flushed, by slot
sleep_at:  .word 0                     # NPROC words: the sleepers' list, the
                                       # processes that sleep or have an alarm
                                       # (sched.rs), nsleep of them
nsleep:    .word 0
run_at:    .word 0                     # NPROC words: the run queue, a ring of
                                       # the ready, oldest first (sched.rs),
run_head:  .word 0                     # its oldest's index
nrun:      .word 0                     # and how many it holds

# What each hart did with its time, for hartinfo (info.rs), by index.
hart_started: .words NHART             # the time when the kernel started it,
hart_startedh: .words NHART            # low word and high
hart_user:  .words NHART               # ticks it ran processes (ktrap adds them)
hart_idle:  .words NHART               # ticks it waited for work (idle)
hart_ran:   .words NHART               # the time it last resumed a process, 0
                                       # while in the kernel (resume, ktrap)
hart_waits: .words NHART               # the time it began to wait for work, 0
                                       # while not idle (kernel/sched.s)
booted:     .word 0                    # the real-time clock at boot, Unix seconds
load_avg:   .words 3                   # load averages, LOAD_ONE a process (sched.rs)
next_load:  .word 0                    # when the next sample is due, low word
next_loadh: .word 0                    # and high
down:       .word 0                    # 0, or how far shutting down has come once
                                       # init has died (down.rs),
down_at:    .word 0                    # and when it goes on at the latest, low word
down_ath:   .word 0                    # and high

names:  .words NSRV * SRV / 3          # server names (rust/trykern/src/names.rs)


numbuf: .zero 16
numbuf_end:

        .equ  kstack_top, P_KDATA * PAGE + 9843 - KOFF   # top of the data page

kversion:     .string "0.1.0"         # pyproject.toml's version (tests/test_boot.py)
msg_version:  .string "trylobite: version "
msg_about:    .string ", a microkernel for detrytus, the balanced-ternary machine\n"
msg_memory:   .string "trylobite: memory: "
msg_pages:    .string " pages ("
msg_trytes:   .string " trytes), "
msg_free:     .string " free\n"
msg_harts:    .string "trylobite: harts: "
msg_irq:      .string "trylobite: irq0: interrupt controller, "
msg_irq_at:   .string " sources"
msg_cons:     .string "trylobite: cons0: console"
msg_disk:     .string "trylobite: disk0: block device, "
msg_blocks:   .string " blocks"
msg_nodisk:   .string "no disk"
msg_net:      .string "trylobite: net0: network device, "
msg_nolink:   .string "no link"
msg_empty:    .string ""
msg_atpage:   .string ", at page "
msg_slots:    .string "trylobite: process table: "
msg_progs:    .string " slots, "
msg_image:    .string " programs in the image\n"
msg_init:     .string "trylobite: starting init\n"
msg_proc:     .string "trylobite: process "
msg_exited:   .string " exited with code "
msg_killed:   .string " killed\n"
msg_fault:    .string "trylobite: process "
msg_cause:    .string " faulted, cause "
msg_at:       .string " at address "
msg_insn:     .string " instruction "
msg_done:     .string "trylobite: all processes exited after "
msg_ticks:    .string " timer interrupts\n"
msg_deadlock: .string "trylobite: deadlock, every process is waiting\n"
msg_panic:    .string "trylobite: panic, trap in the kernel, cause "
msg_down:     .string "trylobite: init has died, shutting down\n"
msg_off:      .string "trylobite: every server is done, powering off\n"
msg_busy:     .string "trylobite: a server is still busy, powering off\n"
msg_noinit:   .string "trylobite: cannot start init\n"
msg_toosmall: .string "trylobite: too little memory: "
msg_needs:    .string " pages of RAM, the kernel needs "
msg_badimage: .string "trylobite: program image "
msg_badpages: .string " has a bad size word: "
msg_rpanic:   .string "trylobite: panic in the kernel's Rust\n"
msg_hart:     .string "trylobite: hart "
msg_joined:   .string " joined\n"
msg_left:     .string " left\n"

# The stack grows down from kstack_top towards the data: keep it room.
        .equ  KSTACK_ROOM, 2187        # trytes, far more than the deepest call
                                       # (checked at the top of this file)
