# Kernel entry: the firmware drops here in ring 0, running on the boot
# address space. Hart 0 sets up traps and the page allocator, says what
# it found (boot.tst), spawns program 0 (init), starts the other harts and
# the timer and runs init. The other harts enter at ksecondary and look
# for work.

        .compress
kentry:
        la    gp, kgp                  # every global is reached through gp
        mv    tp, a1                   # the hart's number, from the firmware
        mv    s1, a2                   # how to boot, from the boot ROM: init's
        la    t0, ktrap
        csrw  stvec, t0
        li    t0, 0                    # csrw from zero would only read
        csrw  sscratch, t0             # zero while in the kernel (see ktrap)
        call  klock_take               # the other harts wait until init runs
        li    sp, kstack_mid           # this hart's kernel stack (kernel/data.s):
        shi   t0, tp, 7                # hart 0's top, 2187 trytes a hart
        add   sp, sp, t0
        call  k$page_init              # the free pages (pages.tst)
        call  log_init                 # the log keeps the boot report too
        call  k$boot_report            # what it found, before init runs
        mv    a0, s1
        call  k$spawn_init             # init: everything else is its to start
        beqz  a0, no_init
        call  k$start_harts
        call  timer_on
        call  klock_give               # pick runs without K (design 7, C2)
        j     pick                     # init, the only process

ksecondary:
        la    gp, kgp
        mv    tp, a1
        la    t0, ktrap
        csrw  stvec, t0
        li    t0, 0
        csrw  sscratch, t0
        li    a0, 0                    # K, and what it waited for it is
        call  krelock                  # its own, no process's (lfold)
        li    sp, kstack_mid           # this hart's kernel stack (kernel/data.s):
        shi   t0, tp, 7                # hart 0's top, 2187 trytes a hart
        add   sp, sp, t0
        call  k$hart_joins             # awake, for stuck (harts.tst)
        call  timer_on
        call  klock_give               # K was only the wait for hart 0's boot
        j     pick

# timer_on: this hart's first slice, and its timer interrupt enabled;
# on hart 0, hot-plug events too. Clobbers a0, a1, t0.
timer_on:
        addi  sp, sp, -3
        sw    ra, 0(sp)
        call  slice_end
        csrw  stimecmp, a0             # interrupts are off: the two words
        csrw  stimecmph, a1            # go in either order (isa.md 8.4)
        lw    ra, 0(sp)
        addi  sp, sp, 3
        li    t0, IE_TIMER
        bnez  tp, 1f
        li    t0, IE_TIMER + IE_EXT
1:      csrw  sie, t0
        ret

no_init:
        la    a0, msg_noinit
        call  kputs
        li    a0, HALT_NOINIT
        j     halt
        .nocompress
