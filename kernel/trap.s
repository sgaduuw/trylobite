# Trap entry and exit. While a process runs, sscratch holds its process
# record; in the kernel it holds 0. Swapping sp with sscratch on entry
# therefore yields the record to save into, or 0 for a trap taken inside
# the kernel itself, which is a kernel bug. sscratch is per hart, and the
# process's record is this hart's alone while the process is ST_RUNNING,
# so saving needs no lock.

        .assert NPROC == 3 * 3 * 3 * 3 * 3, "resume multiplies by NPROC with shi by 5: it must be 3^5"
        .compress
ktrap:
        csrrw sp, sscratch, sp         # sp = process record, sscratch = user sp
        beqz  sp, kpanic
        swm   sp, t6, (sp)             # register r at 3 * (r + 13) (layout.s):
                                       # r0's slot gets 0, sp's the record's
                                       # address until the user's sp below
        la    gp, kgp                  # the kernel's gp, before any global
        csrr  t0, sscratch
        sw    t0, 0(sp)                # the user's sp
        csrr  t0, stpc
        sw    t0, PCB_PC(sp)
        li    t0, 0                    # csrw from zero would only read
        csrw  sscratch, t0
        li    t0, PTBR_BOOT            # the kernel's own page table: the
        csrw  ptbr, t0                 # process's may be freed by another
                                       # hart, once the lock is split, while
                                       # this one is in the kernel (syscall.s)
        mv    s0, sp                   # s0: the current process, from here on
        lw    tp, PCB_HART(s0)         # tp: this hart's number (see resume)
        addi  t5, tp, HART_MAX         # t5: its entry in the hart tables
        shi   t5, t5, 1                # (klock_take leaves t5 alone, and
                                       # the window and lfold take it)
        csrr  t0, time                 # its stretch of user mode ends now:
        la    t2, hart_left            # the one word written before the
        add   t2, t2, t5               # lock (tests/test_proc_times.py)
        sw    t0, 0(t2)
        li    s1, 1                    # s1: 1 for a trap that runs without K,
        csrr  t0, stcause              # the timer's (C2), the devices' (C3),
        li    t1, CAUSE_TIMER          # a call in free_calls (kernel/data.s)
        beq   t0, t1, 7f               # and a load's or store's page fault
        li    t1, CAUSE_EXTERNAL       # (C4b, space.tst's page_fault); 0 for
        beq   t0, t1, 7f               # every other, which takes K here and
        li    s1, 0                    # gives it before resume, pick or
        li    t1, CAUSE_SYSCALL        # schedule, which run without it
        bne   t0, t1, 4f
        lw    a0, PCB_A0(s0)
        call  kfree_call
        mv    s1, a0
        j     6f
4:      li    t1, CAUSE_LOAD_PAGE      # after the call's test, which every
        beq   t0, t1, 3f               # call passes
        li    t1, CAUSE_STORE_PAGE
        bne   t0, t1, 6f
3:      li    s1, 1
6:      bnez  s1, 7f
        call  klock_take
7:      call  hopen                    # this hart's counters, in its window:
        mv    t2, s0                   # what it waited for K is the
        call  lfold                    # process's, of its kernel time
                                       # (hopen's fence: hart_left, then the floor, 5.5)
        la    t2, hart_left            # The stretch ends at the later of
        add   t2, t2, t5               # the trap and where a look under
        lw    t0, 0(t2)                # the lock counted it to (hart_seen,
        la    t2, hart_seen            # info.tst's user_end): a look in the
        add   t2, t2, t5               # moment between the csrr and the
        lw    t1, 0(t2)                # store above counted it up to its
        sub   t3, t1, t0               # own clock, and no later look may
        blez  t3, 5f                   # show less
        mv    t0, t1
5:      lw    t2, PCB_RAN(s0)          # the ticks it ran since resume, to
        sub   t0, t0, t2               # the process and the hart, at once
        sw    zero, PCB_RAN(s0)        # under the lock
        lw    t2, PCB_CPU(s0)
        add   t2, t2, t0
        sw    t2, PCB_CPU(s0)
        la    t2, hart_ran
        add   t2, t2, t5
        sw    zero, 0(t2)
        la    t2, hart_user
        add   t3, t5, t2               # (t5 stays: hclose takes it)
        lw    t2, 0(t3)
        add   t2, t2, t0
        sw    t2, 0(t3)
        call  hclose
        li    sp, kstack_mid           # this hart's kernel stack (kernel/data.s):
                                       # tp is set above; t0 is free
        shi   t0, tp, 7                # hart 0's top, 2187 trytes a hart
        add   sp, sp, t0
        lw    t0, PCB_KILLED(s0)       # killed while it ran: it goes before
        bnez  t0, 8f                   # anything it asked for happens

        csrr  t0, stcause
        li    t1, CAUSE_TIMER
        beq   t0, t1, on_timer
        li    t1, CAUSE_SYSCALL
        beq   t0, t1, on_syscall
        li    t1, CAUSE_EXTERNAL
        beq   t0, t1, on_external
        j     on_fault
8:      beqz  s1, on_kill              # a trap that skipped K: the ending
        li    a0, 0                    # needs it, and its wait is the
        call  krelock                  # hart's (lfold)
        csrr  t0, stcause              # a free call's ending counted, under
        li    t1, CAUSE_SYSCALL        # K, so a test can tell it came this
        bne   t0, t1, on_kill          # way; not a timer trap's (C2)
        la    t0, free_kills
        lw    t1, 0(t0)
        addi  t1, t1, 1
        sw    t1, 0(t0)
        j     on_kill

# Run the process whose record is in s0: switch to its page table (the
# kernel is mapped, globally, in every one) just before it returns, restore
# its registers and return to ring -1. It runs without K (design 7, C2):
# the record is this hart's while the process is ST_RUNNING, and what it
# reads of another's it reads as said below.
#
# Each process has its own ASID, its slot number plus 1, so switching
# needs no fence.vm, except when the slot has been reused since this hart
# last ran it: then this hart's TLB may still hold the old tenant's
# translations for that ASID. spawn counts each slot's tenants in epochs;
# each hart flushes an ASID when it first sees a new epoch for it. A new
# epoch is also where new text may be: spawn, spawnw, spawnas and loadw
# copy a program only into a slot claim has just given a new epoch, so
# the same branch runs fence.i, and the hart drops any code it decoded
# from those pages before (isa.md 5.5, #278). The locks order the copying
# hart's stores before it: spawn's PROC and P[child], then SCHED as it
# makes the child ready, and pick's SCHED and P[q] here, each take an
# acquire and each give a release (kernel/lock.s).
#
# PCB_KILLED and PCB_SIGNOTE are read without the lock that posts them: one
# posted just after the look waits for the thread's next trap, as for a
# thread running on another hart (signal.tst).
resume:
        lw    t0, PCB_KILLED(s0)       # killed while it waited or was ready
        bnez  t0, 6f
        lw    t0, PCB_SIGNOTE(s0)      # a signal may be there for it: take
        bnez  t0, on_signal            # it before it runs on (signal.tst)
        lw    t0, procs_at
        sub   t0, s0, t0
        li    t1, PCB_SIZE
        div   t2, t0, t1               # t2: the slot
        lw    t0, epochs_at
        shi   t3, t2, 1
        add   t0, t0, t3
        lw    t4, 0(t0)                # t4: its epoch
        mv    t0, tp
        addi  t0, t0, HART_MAX
        shi   t0, t0, 5
        add   t0, t0, t2
        shi   t0, t0, 1
        lw    t1, seen_at
        add   t0, t0, t1               # t0: the epoch this hart last saw
        lw    t1, 0(t0)
        beq   t1, t4, 1f
        sw    t4, 0(t0)
        addi  t2, t2, 1                # the ASID
        fence.vm zero, t2
        fence.i                        # its text may be new (#278)
1:      lw    t0, PCB_SLICE(s0)        # its slice ends when pick said, not
                                       # a slice after each call it makes,
        lw    t2, PCB_SLICEH(s0)       # but no later than the earliest
        lw    t1, sleepers             # sleeper's time, which only a pick
        beqz  t1, 3f                   # wakes: a long slice must not make
2:      lw    t1, next_wakeh           # sleepers and alarms late. Times
        fence r, r                     # are two words (t0, t2 and t3, t1),
        lw    t3, next_wake            # SCHED's and read without it: high,
        fence r, r                     # low, high, again until the high
        lw    t4, next_wakeh           # word held (design 3.1). A pair torn
        bne   t1, t4, 2b               # anyway costs a slice at most.
        blt   t2, t1, 3f               # The high words decide, the low
        bgt   t2, t1, 4f               # ones only when they are equal
        bge   t3, t0, 3f
4:      mv    t0, t3
        mv    t2, t1
3:      csrw  stimecmp, t0             # interrupts are off: the two words
        csrw  stimecmph, t2            # go in either order (isa.md 8.4)
        lw    t0, PCB_RETRY(s0)        # its call runs again: a server woken
        bnez  t0, retry                # in receive or lookup (ipc.tst, names.tst)
        call  k$wake_one               # what is still ready gets a hart
                                       # (harts.tst): every way back to user
                                       # mode passes here
        call  kflush                   # what this pass printed, a line at most
        addi  t5, tp, HART_MAX         # t5: its entry in the hart tables,
        shi   t5, t5, 1                # for the window and lfold
        call  hopen
        sw    tp, PCB_HART(s0)         # for ktrap, which cannot read hartid;
        fence w, w                     # only here, after the open count and
                                       # before the data: a look that sees
                                       # the data sees the hart, and one that
                                       # sees this hart sees its window (proc)
        mv    t2, s0                   # what it waited for the finer locks,
        call  lfold                    # to the process it runs (lfold)
        la    t2, hart_ran             # this hart is in user mode from now
        add   t1, t5, t2               # (hartinfo), and so is the process
                                       # (ktrap counts it; proc reads it):
                                       # here, not before retry, which runs
        csrr  t0, time                 # its call again in the kernel and
        sw    t0, 0(t1)                # may block it there. hart_left and
        sw    t0, PCB_RAN(s0)          # hart_seen start where it does: a
        li    t2, hart_left - hart_ran # time left over would read as after
        add   t2, t1, t2               # it once the low word wrapped
        sw    t0, 0(t2)                # (tests/test_proc_times.py)
        li    t2, hart_seen - hart_ran
        add   t2, t1, t2
        sw    t0, 0(t2)
        call  hclose
        lw    t0, PCB_PC(s0)
        csrw  stpc, t0
        li    t0, -1                   # PR = -1: tret returns to user mode
        csrw  ststatus, t0
        lw    t0, PCB_PTBR(s0)         # its page table, last of all: until
        csrw  ptbr, t0                 # here the kernel runs on its own
        csrw  sscratch, s0             # the record is ours: restoring needs no lock
        lwm   sp, t6, (s0)             # every register, sp from its slot at 0
        tret                           # (lwm reads s0 before it loads any)
6:      li    a0, 0                    # killed: K for what follows, its
        call  krelock                  # wait the hart's, as the thread's
        j     on_kill                  # PCB_HART may be another's yet (lfold)

# retry: run the system call of the process in s0 again, on the kernel's
# page table as every call runs (it reads the arguments through the direct
# map, mem.tst).
retry:
        sw    zero, PCB_RETRY(s0)
        addi  t5, tp, HART_MAX         # the thread is this hart's from here,
        shi   t5, t5, 1                # as resume makes it (in a window,
        call  hopen                    # design 5.5): its call runs here, and
        sw    tp, PCB_HART(s0)         # its waits in it are its own (lfold,
        fence w, w                     # syscall.s), wherever it ran before
        call  hclose
        lw    a0, PCB_A0(s0)           # a call that runs without K runs so
        call  kfree_call               # again (s1, as ktrap sets it); one
        mv    s1, a0                   # that needs K takes it, its wait
        bnez  s1, 1f                   # the thread's
        mv    a0, s0
        call  krelock
1:      li    sp, kstack_mid           # this hart's kernel stack (kernel/data.s):
        shi   t0, tp, 7                # hart 0's top, 2187 trytes a hart
        add   sp, sp, t0
        j     syscall_again

on_timer:
        call  slice_end                # the process's state is saved: a0
        csrw  stimecmp, a0             # and a1 are free, and interrupts
        csrw  stimecmph, a1            # are off (isa.md 8.4)
        la    t1, ticks                # read without a lock (info, sched.s)
        li    t0, 1
        amoadd zero, t0, (t1)
        j     schedule                 # the current process stays ready

# Devices and hot-plug events, on hart 0; the interrupted process carries
# on. A reader that console input woke waits for a hart like any other.
# Without K (design 7, C3): the devices are DEV's, each driver's mark its
# own lock's.
on_external:
        call  k$hotplug_events
        call  k$device_irqs
        j     resume

# A process faulted: if a load or store faulted on a page it has (a walk
# that missed a new entry), let it walk again; if its stack has reached
# pages it does not have yet, map them; and if it divided by zero and
# catches SIGFPE, start its handler, and let it go on (k$fault); else
# report it, end it, and carry on with the others. A load's or store's
# page fault comes without K (s1, C4b), which it takes only to end.
on_fault:
        mv    a0, s0
        csrr  a1, stcause
        csrr  a2, stval
        call  k$fault
        beqz  a0, 2f
        bnez  s1, resume               # a page fault, which came without K
        call  klock_give               # (leaves a0)
        j     resume
2:      beqz  s1, 3f
        li    a0, 0                    # a page fault that ends: release
        call  krelock                  # needs K, its wait the hart's (lfold)
3:      la    a0, msg_fault            # holding K, for release
        call  kputs
        call  current_pid
        call  kputn
        la    a0, msg_cause
        call  kputs
        csrr  a0, stcause
        call  kputn
        csrr  t0, stcause              # tval: the instruction word for
        la    a0, msg_insn             # these two causes (0 for a privileged
        li    t1, CAUSE_ILLEGAL        # one), else an address (detrytus
                                       # isa.md 6.1, 7.1, 9.6)
        beq   t0, t1, 1f
        li    t1, CAUSE_DIV_ZERO
        beq   t0, t1, 1f
        la    a0, msg_at
1:      call  kputs
        csrr  a0, stval
        call  kputn
        li    a0, 10
        call  kputc
        li    t0, WAIT_FAULTED         # for its parent's wait
        sw    t0, PCB_A0(s0)
        csrr  t0, stcause
        sw    t0, PCB_A1(s0)
        j     release

# The process or thread in s0 was killed (kill_pid, or its process
# ending): end it, as wait reports (thread.tst, on_kill, says so).
on_kill:
        mv    a0, s0
        call  k$on_kill
        j     release

# The thread in s0 has a signal to take (PCB_SIGNOTE): take_signal takes
# one, ending the process or starting its handler, or clears the note;
# then resume looks again. A thread of a stopped process parks instead
# (ST_STOPPED), and another runs. resume comes here without K: take_signal
# needs it, and its wait is the hart's, as the thread's PCB_HART may be
# another's yet (lfold). It gives K before either.
on_signal:
        li    a0, 0
        call  krelock
        mv    a0, s0
        call  k$take_signal
        call  klock_give               # (leaves a0)
        beqz  a0, resume
        j     pick

# A trap inside the kernel: nothing to save, nowhere to return to.
kpanic:
        la    gp, kgp                  # in case the trap came before ktrap set it
        li    sp, kstack_mid           # this hart's kernel stack (kernel/data.s):
                                       # tp is the kernel's while sscratch is 0,
                                       # but for ktrap's two lines that set it
        shi   t0, tp, 7                # hart 0's top, 2187 trytes a hart
        add   sp, sp, t0
        la    a0, msg_panic
        call  kputs
        csrr  a0, stcause
        call  kputn
        li    a0, 10
        call  kputc
        li    a0, 99
        j     halt
        .nocompress
