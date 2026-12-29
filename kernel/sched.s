# Round-robin scheduling, under the kernel lock and SCHED (sched.tst): a
# call that ran without K takes it first (syscall.s), until phase C2.

# schedule: s0, preempted or yielding, can run again after those ready
# (sched.tst), and this hart picks. Who comes here says so: one that slept
# or ended goes to pick, as its record may be another hart's by now.
        .compress
schedule:
        mv    a0, s0
        call  k$requeue

# pick: run the process that has been ready longest (k$pick,
# tryst/kernel/sched.tst, which also wakes the sleepers whose time has
# come); or leave, if the platform asked this hart to go.
pick:
        addi  t0, tp, HART_MAX
        shi   t0, t0, 1
        la    t1, leaving
        add   t0, t0, t1
        lw    t1, 0(t0)
        bnez  t1, hart_leave
        call  k$pick
        beqz  a0, 1f
        mv    s0, a0                   # it is ST_RUNNING now
        call  slice_end                # a whole slice from now: its own,
        sw    a0, PCB_SLICE(s0)        # which each resume arms until the
        sw    a1, PCB_SLICEH(s0)       # next pick, its calls included
        j     resume
1:      call  k$stuck                  # nobody is ready: why?
        beqz  a0, idle                 # someone may yet wake
        li    t0, 1
        bne   a0, t0, 5f
        la    a0, msg_done             # every process has ended
        call  kputs
        lw    a0, ticks
        call  kputn
        la    a0, msg_ticks
        call  kputs
        li    a0, 0
        j     halt
5:      la    a0, msg_deadlock         # some wait, and nobody can wake them
        call  kputs
        li    a0, 1
        j     halt

# idle: offer this hart for work (wake_one rings its doorbell), let the
# lock go and wait. It comes holding the SCHED that k$pick found the
# queue empty in, and puts itself on the list in that hold (design 5.1).
# The doorbell stays rung while a word waits in this hart's mailbox, so
# a wake-up sent between giving the lock and the wfi is not lost. Only
# the doorbell is enabled meanwhile: a pending timer would end every
# wait at once.
idle:
        mv    t0, tp
        addi  t0, t0, HART_MAX
        shi   t0, t0, 1
        la    t1, idle_harts
        add   s1, t0, t1               # s1: this hart's entry
        li    t0, 1
        sw    t0, 0(s1)
        lw    t0, nidle
        addi  t0, t0, 1
        sw    t0, nidle
        li    t0, IE_SOFT
        bnez  tp, 2f
        li    t0, IE_SOFT + IE_EXT     # hart 0 also wakes for hot-plug events
2:      lw    t1, sleepers             # and for the earliest sleeper's time
        beqz  t1, 2f
        lw    t1, next_wake            # (interrupts are off in the kernel,
        csrw  stimecmp, t1             # so the two words go in either
        lw    t1, next_wakeh           # order: detrytus isa.md 8.4)
        csrw  stimecmph, t1
        addi  t0, t0, IE_TIMER
2:      csrw  sie, t0
        la    t0, sched_lk             # pick's hold ends with the insert
        li    t1, LOCK_SCHED           # and the timer's time
        call  lgive
        call  kflush                   # what this pass printed
        addi  t5, tp, HART_MAX         # t5: its entry in the tables of
        shi   t5, t5, 1                # what harts do with their time
        call  hopen                    # its counters, in its window
        la    t1, hart_waits           # it waits from now (hartinfo)
        add   t1, t1, t5
        csrr  t2, time
        sw    t2, 0(t1)
        la    t6, hart_woke            # t6: when its wfi ends, 0 till then
        add   t6, t6, t5
        sw    zero, 0(t6)
        li    t1, hart_dozed - hart_woke # and how far a look counted it
        add   t1, t6, t1               # (hart_dozed, info.tst's idle_end):
        sw    t2, 0(t1)                # from its start, so far
        call  hclose
        call  klock_give               # on the kernel's page table (ktrap)
        wfi
        csrr  s2, time                 # it has work from now: re-taking the
        sw    s2, 0(t6)                # lock counts as waiting for it (HI_LOCK),
        call  klock_take               # and hartinfo ends its idle here, or
        la    t0, sched_lk             # where a look counted it to. Off the
        li    t1, LOCK_SCHED           # list under SCHED right after K (5.4),
        call  ltake                    # and before lfold: its wait is no
        lw    t0, 0(s1)                # process's either
        beqz  t0, 4f                   # (still on it: nobody rang it)
        sw    zero, 0(s1)
        lw    t0, nidle
        addi  t0, t0, -1
        sw    t0, nidle
4:      la    t0, sched_lk
        li    t1, LOCK_SCHED
        call  lgive
        call  hopen
        li    t2, 0                    # (its lock waits are no process's)
        call  lfold
                                       # (hopen's fence: hart_woke, then the floor, 5.5)
        li    t1, hart_dozed - hart_woke
        add   t1, t6, t1               # it to, if later: no later look may
        lw    t1, 0(t1)                # show less
        sub   t3, t1, s2
        blez  t3, 5f
        mv    s2, t1
5:
        la    t1, hart_waits           # the ticks it waited, under the lock
        add   t1, t1, t5               # as hartinfo reads them
        lw    t0, 0(t1)
        sw    zero, 0(t1)
        sub   t0, s2, t0
        la    t1, hart_idle
        add   t1, t1, t5
        lw    t2, 0(t1)
        add   t2, t2, t0
        sw    t2, 0(t1)
        call  hclose
        li    t0, V_HART
1:      lw    t1, HC_RECEIVE(t0)       # empty the mailbox: no wake-up can
        bgez  t1, 1b                   # arrive now, with the entry cleared
        bnez  tp, 3f
        call  k$hotplug_events
        call  k$device_irqs
3:      call  timer_on
        j     pick

# a0 = the number of the process in s0.
current_pid:
        lw    t0, procs_at
        sub   t0, s0, t0
        li    t1, PCB_SIZE
        div   a0, t0, t1
        ret

# slice_end: a0, a1 = the time QUANTUM ticks from now, its low and high
# words. The clock is read high, low, high, again until the high word
# held, so the two agree (detrytus isa.md 8.2), and a low word that
# wraps carries into the high. Clobbers t0.
slice_end:
1:      csrr  a1, timeh
        csrr  a0, time
        csrr  t0, timeh
        bne   a1, t0, 1b
        addi  t0, a0, QUANTUM
        bge   t0, a0, 2f
        addi  a1, a1, 1
2:      mv    a0, t0
        ret

# Reset the device whose registers are centred on a0: once this returns
# it writes no RAM until a driver gives it a command, so the pages the last
# one gave it may be freed. The load shows every earlier command done, and
# the fence keeps the pages' next use after it (detrytus platform.md,
# Resetting a device). Clobbers t0.
device_reset:
        sw    zero, DEV_RESET(a0)
        lw    t0, DEV_RESET(a0)
        fence i, rw
        ret

# Power off with exit code a0.
halt:
        mv    t5, a0                   # what is left of this hart's line
        la    a0, msg_none             # first, with no lock: a panic may
        call  kputs_raw                # come while it holds C
        mv    a0, t5
        li    t0, V_POWER
        sw    a0, 0(t0)                # the machine stops here
1:      j     1b
        .nocompress
