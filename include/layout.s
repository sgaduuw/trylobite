# Constants shared by the firmware, the kernel and user programs.
# Everything that has to agree on an address or a number lives here.
#
# How much RAM the machine has is not here: the kernel reads it at boot
# from the platform's RAM size register (V_POWER + POWER_RAM).

        .equ  PAGE, 19683                 # trytes in a page (3^9)
        .equ  SUPER, 129140163            # trytes in a mid-level superpage (3^17)
        .equ  SUPER_PAGES, 6561           # ... and its pages (3^8)
        .equ  ROOT_SUPER, 847288609443    # trytes in a root-level superpage (3^25)
        .equ  ROOT_PAGES, 43046721        # ... and its pages (3^16)

# --- physical memory -----------------------------------------------------------
# Page 0 is the boot page: a jump to the firmware when the image is loaded
# as a program file, detrytus' boot ROM when it boots from a disk.
# Positive pages are RAM; negative ones devices.

        .equ  P_KDATA,    1               # kernel data
        .equ  P_KCODE,    2               # kernel code, NKCODE pages from here
        .equ  NKCODE,     6               # (include/kernel.s checks it fits)
        .equ  FW_ROOM,    243             # the firmware (firmware/boot.s): the
                                          # last trytes of the last code page,
        .equ  FW_BOOT, (P_KCODE + NKCODE - 1) * PAGE + 9840 - FW_ROOM + 3
                                          # from here, physical and untranslated:
                                          # where every hart starts, and a disk's
                                          # boot record's entry
        .equ  P_BOOTROOT, P_KCODE + NKCODE   # the boot address space's root table
        .equ  P_BOOTMID,  P_BOOTROOT + 1  # ... and its mid table
        .equ  P_KLEAF,    P_BOOTROOT + 2  # the kernel's leaf table, shared by all
        .equ  P_KSTACK,   P_BOOTROOT + 3  # the kernel stacks, one a hart (kernel/data.s)
        .equ  P_PROG0,    P_KSTACK + 1    # program images, as loaded: NPROG of
                                          # them, as the build declares, one after
                                          # another from here, a page each unless
                                          # one says it takes more (IMAGE_PAGES).
                                          # The kernel copies one into fresh pages
                                          # for each process it spawns; the pages
                                          # after the last image are free
        .equ  NPROG_MAX, 27               # programs a build may add
        .equ  IMAGE_PAGES, -9840          # a program image's first word, from its
                                          # page's centre: 0 for an image of one
                                          # page, else how many pages it takes, the
                                          # next image starting after its last. A program of several
                                          # sets it with .org V_USER + IMAGE_PAGES:
                                          # the stack's end of its first page, which
                                          # the kernel reads before the stack grows
        .equ  POWER_PA, -2 * PAGE         # power-off register, for firmware
        .equ  POWER_RAM, 3                # with the power-off register: reads
                                          # how many RAM pages the machine has
        .equ  POWER_CLOCK, 6              # ... the real-time clock: seconds since
                                          # 1970-01-01 UTC; reading it latches
        .equ  POWER_CLOCK_US, 9           # ... the microseconds past that second
                                          # (detrytus platform.md, The real-time
                                          # clock)
        .equ  POWER_MONO, 12              # ... the monotonic clock: seconds since
                                          # the machine started; reading it latches
        .equ  POWER_MONO_NS, 15           # ... the nanoseconds past that second
                                          # (detrytus platform.md, The monotonic
                                          # clock)

# --- virtual memory ------------------------------------------------------------
# Every address space has the same regions, all in root entry 0, a mid
# table, so that every kernel address lies within +-2^31 and is a Rust
# pointer (detrytus docs/rust.md, Pointers):
#  -16..-1  the direct map: kernel virtual = physical + DMAP, mid-level
#           superpages of physical pages centred on 0, SUPER_PAGES, ...
#           15 * SUPER_PAGES, so every page up to MEM_MAX
#    0  the kernel, through the shared leaf table; page 0 left unmapped
#   +1  the process's own leaf table
# so a new address space shares everything but its mid table entry +1.

        .equ  DMAP_SUPERS, 16             # mid entries the direct map takes: -16 to -1
        .equ  DMAP, -DMAP_SUPERS * SUPER  # direct map offset
        .equ  MEM_MAX, 101695             # the last page the direct map reaches:
                                          # RAM past it goes unused
        .assert MEM_MAX == (DMAP_SUPERS - 1) * SUPER_PAGES + (SUPER_PAGES - 1) / 2, "MEM_MAX is not the direct map's last page"
        .assert DMAP - SUPER / 2 > -2147483648, "the direct map reaches below -2^31"
        .equ  KOFF, (P_KCODE + NKCODE + 15) * PAGE   # kernel data and code: virtual =
                                          # physical - KOFF, so pages -22 (data) and
                                          # -21 to -16 (code)
        .equ  V_DISK,    -9 * PAGE        # block device
        .equ  V_IRQ,     -8 * PAGE        # interrupt controller
        .equ  V_HARTS,   -7 * PAGE        # hart controller: every hart's slot
        .equ  V_HART,    -6 * PAGE        # ... and this hart's own
        .equ  V_POWER,   -5 * PAGE        # power-off register
        .equ  V_CONSOLE, -4 * PAGE        # console output register
        .equ  HALT_NOINIT, 98             # power-off code: init could not start
        .equ  HALT_INIT, 97               # ... or it died, and the kernel shut down
        .equ  DOWN_WAIT, 5000000          # ticks each stage of that may take
                                          # (tryst/kernel/down.tst)
        .equ  CONSOLE_IN, 3               # with V_CONSOLE: the next input code
                                          # point, or one of these when there is none:
        .equ  CONSOLE_EMPTY, -1           # nothing yet: more may come
        .equ  CONSOLE_CLOSED, -2          # nothing more will come
        .equ  P_CONSOLE, -1               # the console's physical page
        .equ  CTRL_C, 3                   # typed while the console has a
                                          # foreground process: kills it
        .equ  CTRL_Z, 26                  # ... and this stops it (SIGTSTP)
        .equ  V_USER, SUPER               # every process runs from here
        .equ  LEAF_HALF, 3280             # a leaf table's entries run from
                                          # -LEAF_HALF to +LEAF_HALF: the process's
                                          # pages are V_USER + PAGE * k for those k
        .assert 2 * LEAF_HALF + 1 == SUPER_PAGES, "LEAF_HALF is not half a leaf table"
        .equ  USER_LOW, V_USER - PAGE * LEAF_HALF - 9841   # its lowest tryte
        .equ  USER_TOP, V_USER + PAGE * LEAF_HALF + 9842   # the first tryte past
                                          # its highest
        # Its image runs up from its own page (leaf entry 0) through as
        # many pages as it takes (PCB_IMAGE), and its heap follows on
        # from there (SYS_BRK). Its stack runs down from below the image,
        # through the lower half of its own page and on into the pages
        # below, which the kernel maps as the stack reaches them
        # (STACK_LEAF, PCB_STACK); the block windows and device pages are
        # at the bottom of the leaf table, out of everything's way.
        .equ  V_BLOCK, V_USER - PAGE * LEAF_HALF   # its block windows, NWIN
                                          # pages from here (leaf entries
                                          # -LEAF_HALF on), each made by SYS_WINDOW
        .equ  USER_GP, V_USER             # every process starts with gp here
        .equ  USER_SP, V_USER             # the top of every stack: the image runs
                                          # from V_USER - 1 up. A process starts
                                          # with its environment and arguments
                                          # just below it (spawn), and sp below
                                          # those, at USER_SP less a multiple of
                                          # SP_ALIGN; a server that has none may
                                          # start its stack at USER_SP
        .equ  SP_ALIGN, 144               # what sp starts a multiple of below
                                          # USER_SP: whole words, and the same
                                          # remainder by 16 as USER_SP for Rust

# --- page-table entries (detrytus isa.md 9.3), as values ----------------------

        .equ  PTE_LEAF, 1
        .equ  PTE_PTR,  -1
        .equ  PTE_R,    3
        .equ  PTE_W,    9
        .equ  PTE_X,    27
        .equ  PTE_U,    81
        .equ  PTE_G,    243
        .equ  PTE_A,    729
        .equ  PTE_D,    2187

        .equ  DMAP_PTE, PTE_LEAF + PTE_R + PTE_W + PTE_G + PTE_A + PTE_D   # PPN 0:
                                          # mid entry -16; entry -16 + k adds
                                          # k * SUPER, physical page k * SUPER_PAGES
        .equ  KLEAF_PTR, PTE_PTR + P_KLEAF * PAGE
        .equ  USER_FLAGS, PTE_LEAF + PTE_R + PTE_W + PTE_X + PTE_U + PTE_A + PTE_D

        .equ  PTBR_BOOT, 1 + P_BOOTROOT * PAGE     # mode +, ASID 0
        # A process's ASID is its number plus 1, so ASID 0 stays the boot space's.

# --- traps ---------------------------------------------------------------------

        .equ  CAUSE_SYSCALL, 4
        .equ  CAUSE_TIMER, -1
        .equ  CAUSE_EXTERNAL, -2          # devices and hot-plug events, on hart 0
        .equ  CAUSE_ILLEGAL, 1            # an illegal instruction (detrytus isa.md
                                          # 8.5): tval is the instruction word,
                                          # or 0 for a privileged one
        .equ  CAUSE_LOAD_PAGE, 7          # a load page fault (detrytus isa.md 8.5)
        .equ  CAUSE_STORE_PAGE, 8         # a store page fault: either, in the
                                          # stack's pages not yet mapped, maps them
        .equ  CAUSE_DIV_ZERO, 10          # div, rem, divr or remr by zero (detrytus
                                          # isa.md 7.1, ISA 0.16); tval is the
                                          # instruction word
        .equ  EDELEG_ALL, 88572           # trits 1..10: every exception to ring 0
        .equ  IDELEG_KERNEL, 36           # trits 2 and 3 to ring 0: devices and
                                          # hot-plug events, and the mailbox doorbell
        .equ  IE_TIMER, 3                 # sie trit 1
        .equ  IE_EXT, 9                   # sie trit 2
        .equ  IE_SOFT, 27                 # sie trit 3
        .equ  QUANTUM, 10000              # timer slice, in emulator ticks: 10 ms
        .equ  TIMEH_TICKS, 7625597484987  # what one of timeh is worth: 3^27 ticks.
                                          # The clock counts in 54 trits, read
                                          # as two words, timeh x 3^27 + time
                                          # (detrytus isa.md 8.2), and every time
                                          # the kernel keeps or takes is two
                                          # words too, low then high

# --- harts (detrytus isa.md 5.6, platform.md Harts) ---------------------------
# The kernel runs on harts -HART_MAX .. HART_MAX, the middle nine; others
# the platform may have are left stopped. A slot register of hart h is at
# V_HARTS + 27*h + HC_*, and V_HART + HC_* is the running hart's own.

        .equ  HART_MAX, 4
        .equ  NHART, 2 * HART_MAX + 1

# --- locks (kernel/lock.s; docs/superpowers/specs/2026-12-26-kernel-lock-
# split-design.md, section 6) ---------------------------------------------
# Each lock's rank, as the value a hart adds to its lock_held while it holds
# a lock of that rank: 9 to the power of its place in the order. A hart may
# take a lock only while it holds none of the same or a later rank, which is
# lock_held below that value: two trits a rank keep the earlier ranks' sum
# below it. K, the kernel lock, comes first; the leaves last.
        .equ  LOCK_K, 1                   # K: the kernel lock (klock)
        .equ  LOCK_PROC, 9                # 9: the process tree and its
                                          # lifecycle, the cold paths (proc.tst)
        .equ  LOCK_NAMES, 81              # 9^2: the server names (names.tst)
        .equ  LOCK_DEV, 729               # 9^3: drivers, armed sources and
                                          # the entropy pool (devices.tst)
        .equ  LOCK_D, 6561                # 9^4: a process's descriptors
                                          # (desc.tst); one at a time
        .equ  LOCK_F, 59049               # 9^5: a process's futex waits
                                          # (thread.tst, futex)
        .equ  LOCK_P, 531441              # 9^6: a process record's (ptake); a
                                          # hart holds up to four, in rising
                                          # address order
        .equ  LOCK_SCHED, 4782969         # 9^7: the scheduler (sched.tst)
        .equ  LOCK_PAGES, 43046721        # 9^8: the free pages (pages.tst)
                                          # 9^9 was H, a sequence count since B1
        .equ  LOCK_CLOCK, 3486784401      # 9^10: the time of day's offset
        .equ  LOCK_C, 31381059609         # 9^11: the console and the log
        .equ  CON_LINE, 243               # code points in each hart's line (kernel/console.s)
        .equ  HC_STATE, -12               # -1 absent, 0 stopped, +1 running
        .equ  HC_START_PC, -9
        .equ  HC_START_ARG, -6
        .equ  HC_CONTROL, -3              # +1 starts a stopped hart
        .equ  HC_SEND, 0                  # queue a word, 0 or more: rings its doorbell
        .equ  HC_RECEIVE, 3               # own slot: take a word, or MAILBOX_EMPTY
        .equ  MAILBOX_EMPTY, -1           # no message: test the sign, never the number
        .equ  HC_EVENT, -33               # with V_HART: take a hot-plug event,
                                          # kind + 3*hart (kind +1 added, -1 asked
                                          # to leave), 0 if none

# --- devices (detrytus platform.md, Device interrupts) -----------------------
# Every device source is routed to hart 0, which handles hot-plug events
# too. Source s's registers are at V_IRQ + 9*s + IRQ_*.

        .equ  P_IRQ, -13                  # the interrupt controller's physical page
        .equ  IRQ_SOURCES, 3              # with V_IRQ: the highest source number
        .equ  IRQ_CLAIM, -3               # with V_IRQ: take a source to serve, 0 if none
        .equ  IRQ_COMPLETE, 0             # with V_IRQ: done serving the source written
        .equ  IRQ_ENABLE, 0               # with V_IRQ + 9*s: +1 lets source s interrupt
        .equ  IRQ_ROUTE, 3                # with V_IRQ + 9*s: the hart it interrupts
        .equ  SRC_CONSOLE, 1              # console input: pending while a read
                                          # would not give CONSOLE_EMPTY
        .equ  SRC_DISK, 2                 # block device: a command has finished
        .equ  SRC_NET, 3                  # network device: a send or receive
                                          # has finished

# A device that writes RAM has a RESET register, at the same offset from
# its page's centre on each (detrytus platform.md, Resetting a device): any
# write makes it forget what its driver gave it, and it reads 0 once it
# has. The kernel resets a driver's device as the driver ends.
        .equ  DEV_RESET, 21

# The block device (detrytus platform.md, The block device): registers at
# DISK_* from the centre of its page, physical page P_DISK; its driver,
# the disk server, reaches them at V_DEVICE + PAGE * (SRC_DISK - 1). A
# block is one page.
        .equ  P_DISK, -14                 # the block device's physical page
        .equ  NSRC, 3                     # device sources, 1 to NSRC
        .equ  DISK_BLOCKS, -9             # how many blocks; 0 with no disk
        .equ  DISK_BLOCK, -6              # the first block to move
        .equ  DISK_COUNT, -3              # how many blocks
        .equ  DISK_LIST, 0                # physical address of their page numbers
        .equ  DISK_COMMAND, 3             # BLOCK_READ or BLOCK_WRITE
        .equ  DISK_STATUS, 6              # BLOCK_BUSY, BLOCK_DONE or BLOCK_FAILED
        .equ  DISK_ACK, 9                 # any write ends the interrupt
        .equ  BLOCK_READ, 1
        .equ  BLOCK_WRITE, -1
        .equ  BLOCK_FAILED, -1

# The network device (detrytus platform.md, The network device):
# registers at NET_* from the centre of its page, physical page P_NET;
# its driver, the network server, reaches them at V_DEVICE + PAGE *
# (SRC_NET - 1). A frame is octets, one per tryte, from the Ethernet
# header on, FRAME_MIN to FRAME_MAX of them.
        .equ  P_NET, -16                  # the network device's physical page
        .equ  NET_KA, P_NET * PAGE + DMAP # its centre, for the kernel's boot
                                          # report: the direct map
        .equ  NET_LINK, -24               # +1 with a link, 0 without
        .equ  NET_MAC_HI, -21             # the interface's address, 24 bits
        .equ  NET_MAC_LO, -18             # ... a half
        .equ  NET_DROPPED, -15            # frames dropped on arrival
        .equ  NET_TX_ADDR, -12            # physical address of the frame to send
        .equ  NET_TX_LEN, -9              # ... its length
        .equ  NET_TX_COMMAND, -6          # NET_SEND sends it
        .equ  NET_TX_STATUS, -3           # NET_BUSY, NET_DONE or NET_FAILED
        .equ  NET_TX_ACK, 0               # any write ends the send's interrupt
        .equ  NET_RX_ADDR, 3              # physical address of a receive buffer
        .equ  NET_RX_SIZE, 6              # ... its size
        .equ  NET_RX_COMMAND, 9           # NET_RECEIVE gives it to the device
        .equ  NET_RX_STATUS, 12           # NET_BUSY until a frame is in it
        .equ  NET_RX_LEN, 15              # the frame's length
        .equ  NET_RX_ACK, 18              # any write ends the receive's interrupt
        .equ  NET_SEND, 1
        .equ  NET_RECEIVE, 1
        .equ  NET_BUSY, 1
        .equ  NET_FAILED, -1
        .equ  FRAME_MIN, 14               # an Ethernet header
        .equ  FRAME_MAX, 19683            # a page: the header and 19,669
                                          # octets of payload, more than
                                          # Ethernet's 1,500

# --- system calls: number in a0, arguments in a1, a2 and a3, result in a0 ---
#
# A call whose result is a status, or a value that is never negative (a
# process number, a code point), reports failure with a negative number.
# Test the sign, or compare with the names below; never with a bare -1,
# which on this machine is as ordinary a value as any. A call whose result
# can be any word either has no failure to report (hart: a negative result
# there is a value) or gives the word apart from its status (recv, wait:
# the word in a1).

        .equ  SYS_PUTC,   0               # print code point a1
        .equ  SYS_SEND,   1               # give a2 to process a1: 0 sent,
                                          # E_FULL, E_NOPROC
        .equ  SYS_RECV,   2               # wait for a message: a0 = 0, a1 = the
                                          # value; E_INTR if a caught signal
                                          # cut the wait short
        .equ  SYS_YIELD,  3               # let another process run
        .equ  SYS_EXIT,   4               # stop with exit code a1
        .equ  SYS_GETPID, 5               # a0 = this process's number (for a
                                          # thread, its process's: SYS_GETTID)
        .equ  SYS_PUTS,   6               # print the string at a1, whole: 0 done,
                                          # E_RANGE (outside its page and window)
        .equ  SYS_SPAWN,  7               # start program a1: its process number,
                                          # E_NOSLOT, E_NOPROG, E_NOMEM, and as
                                          # any spawn E_PERM once init has died
        .equ  SYS_HART,   8               # a0 = the hart running the caller,
                                          # -4 to +4
        # 9 was getc: console input is the console server's now
        .equ  SYS_WAIT,  10               # wait for child a1 to end: a0 = how it
                                          # ended, a1 = its exit code or trap cause
        # 11 and 12 were bread and bwrite: the disk is the disk server's now
        .equ  SYS_KILL,  13               # kill(pid, for, sig): send signal a3
                                          # (SIG_ below; 0 only checks) to process
                                          # a1, a child of the caller (a2 =
                                          # FOR_SELF) or, for a driver, of process
                                          # a2: 0 sent, and it ends (before it runs
                                          # again), KILL_CAUGHT (it goes on),
                                          # KILL_ENDED (it had ended already),
                                          # E_NOCHILD, E_INVAL (a3), E_PERM (a2 not
                                          # FOR_SELF from a non-driver); or with
                                          # a2 = KILL_ANY, any process
        .equ  KILL_ENDED, 1               # kill: nothing to end, only to wait for
        .equ  KILL_CAUGHT, 2              # kill: sent, and caught, ignored or
                                          # blocked: the process goes on
        .equ  KILL_STOPPED, 3             # kill: sent, and the process stopped
                                          # (SIGSTOP, SIGTSTP, SIGTTIN, SIGTTOU)
        # 14 was foreground: the console server keeps the foreground now
        .equ  SYS_SPAWNW, 15              # start the program file whose first
                                          # block is in block window a1 (see
                                          # EXEC_MAGIC), as a child of the caller
                                          # (a2 = FOR_SELF) or of process a2, whose
                                          # call the caller holds: its process
                                          # number, E_NOSLOT, E_NOPROG, E_NOMEM,
                                          # E_NOPROC. a3 and a4: its arguments,
                                          # a4 trytes at a3 in the parent's
                                          # memory (see ARG_MAX), or a4 = 0 for
                                          # none; E_INVAL (a4 negative or above
                                          # ARG_MAX), E_FAULT (not all there).
                                          # a5: KEEP_ID, or a user id the child
                                          # runs as, effective and saved (a
                                          # setuid program): only for an
                                          # effective root, else E_PERM; a group
                                          # as well takes SYS_SPAWNAS. E_2BIG:
                                          # its image takes more pages than an
                                          # address space has. Windows a1 on that
                                          # do not hold the whole file leave the
                                          # child ST_LOADING, for SYS_LOADW; a1
                                          # = the trytes still to come (0: it
                                          # has started)
        .equ  FOR_SELF, -1                # spawnw, kill: the caller is the parent
        .equ  KILL_ANY, -2                # kill: any process but init (bin/kill):
                                          # E_NOPROC (none, or ended), E_PERM (init)
        # 16 to 22 were the kernel's file calls: files are the file server's now

# Descriptors (docs/kernel.md, Descriptors). Each process has NDESC of them, 0 to
# NDESC - 1, in its record: each names a server and a handle that server
# gave out, or nothing. Only a server puts one there, with give, into a
# process whose call it holds; a process can copy and close its own, and
# a child starts with copies of its parent's, so 0, 1 and 2 (standard
# input, output and error) pass down. A descriptor call (read, write,
# iocall) is a call to the descriptor's server with an IO_ operation, the
# handle in a3 and two arguments in a4 and a5; it returns the reply's
# first word and leaves a1 to a5 as a call does. IO_ operations are
# negative, and SYS_CALL refuses them, so a server that gets one knows
# the kernel brought it from a descriptor it gave out: a handle is a
# capability. When the last descriptor naming a handle goes (close, dup2
# over it, or its process ending), its server gets a NOTE_CLOSED notice.
# A server whose work can fail or cannot be undone reserves the
# descriptor first and fills it last (SYS_RESERVE, SYS_FILL), so that a
# caller with none free fails before anything is done, and has one only
# once all of it is. A reserved descriptor names nothing: no call, close,
# copy or child reaches it, and dup2 onto it is E_BUSY. When the held
# call ends unfilled (the reply, either process ending), it is free again.
        .equ  SYS_CLOSE, 16               # close(fd): 0, E_BADF
        .equ  SYS_GIVE,  17               # give(pid, handle): put handle 0 to
                                          # NHANDLE - 1 of the caller's in process
                                          # pid's lowest free descriptor; pid must
                                          # wait for the caller's reply: the
                                          # descriptor, E_MFILE (none free),
                                          # E_NOPROC, E_INVAL (no such handle).
                                          # SYS_RESERVE then SYS_FILL, at once
        .equ  SYS_DUP2,  18               # dup2(fd, to): make descriptor to a copy
                                          # of fd, closing what it held: to,
                                          # E_BADF; E_BUSY (to is reserved)
        .equ  SYS_IOCALL, 19              # iocall(fd, op, x, y): the descriptor
                                          # call op (an IO_ operation) with x and
                                          # y: the server's answer; E_BADF, E_INVAL
                                          # (op not an IO_ operation)
        .equ  SYS_READ,  20               # read(fd, buffer, n): iocall with IO_READ
        .equ  SYS_WRITE, 21               # write(fd, buffer, n): iocall with
                                          # IO_WRITE
        .equ  SYS_FDFLAGS, 22             # fdflags(fd, flags): set descriptor fd's
                                          # flags, FD_NOINHERIT or 0: 0, E_BADF,
                                          # E_INVAL (22 was desc, which let a
                                          # process point a descriptor anywhere)
        .equ  FD_NOINHERIT, 1             # a child does not get a copy: for a
                                          # descriptor a parent keeps for later,
                                          # such as a pipe's other end
        .equ  SYS_RESERVE, 66             # reserve(pid): reserve process pid's
                                          # lowest free descriptor for the caller,
                                          # which must hold pid's call, to fill
                                          # before its reply: the descriptor,
                                          # E_MFILE (none free), E_NOPROC
        .equ  SYS_FILL,  67               # fill(pid, fd, handle): put handle 0 to
                                          # NHANDLE - 1 of the caller's in
                                          # descriptor fd, which it reserved for
                                          # pid's call it still holds: fd; E_INVAL
                                          # (no such handle), E_NOPROC (it holds
                                          # no call of pid's: pid's process ended,
                                          # say), E_BADF (fd not so reserved)
        .equ  NDESC,     81               # descriptors per process
        .equ  NHANDLE,  243               # handles a server may give, 0 to 242
        .equ  STDIN,      0
        .equ  STDOUT,     1
        .equ  STDERR,     2
        .equ  IO_READ,   -1               # read(handle, buffer, n): at least 1
                                          # and at most n trytes, waiting for one
                                          # if the server waits; 0 at the end
        .equ  IO_WRITE,  -2               # write(handle, buffer, n): how many
        .equ  IO_LSEEK,  -3               # lseek(handle, offset, whence): the new
                                          # position (files)
        .equ  IO_READDIR, -4              # readdir(handle, buffer): the next
                                          # entry's inode, its name to the buffer;
                                          # 0 at the end (directories)
        .equ  IO_SHUTDOWN, -5             # shutdown(handle): no more writing; the
                                          # other end reads to its end, while this
                                          # one can still read (TCP connections): 0
        .equ  IO_WINSIZE, -6              # winsize(handle): 0, then the rows and
                                          # columns of the terminal behind it in
                                          # the reply's next two words, 0 and 0
                                          # if not known (the console); E_INVAL
                                          # from servers of anything else
        .equ  IO_TIMEOUT, -7              # timeout(handle, read, write): from now
                                          # on a read that waits read ticks with
                                          # no data, or a write that waits write
                                          # ticks with none of it going in,
                                          # answers E_TIMEDOUT (a write with some
                                          # in, how much); 0 waits for ever. The
                                          # connection's, not the descriptor's
                                          # (TCP connections): 0; E_INVAL (below
                                          # 0) and from servers of anything else
        .equ  IO_LISTEN, -8               # listen(handle): notify the caller
                                          # (SYS_NOTIFY) when a read would not
                                          # wait, in place of any other listener:
                                          # 0 (the network); E_INVAL from servers
                                          # of anything else
        .equ  IO_MKDEV,  -9               # mkdev(handle, mode, size): register
                                          # the device a grant names, served by
                                          # the caller's process, with
                                          # permissions mode (0 to 0o777) and the
                                          # size stat reports (0 for none, #305):
                                          # 0; E_BUSY (another server has it),
                                          # E_INVAL (the file server, #297)
        .equ  IO_GRANT,  -10              # grant(handle, name): a descriptor
                                          # for registering the device name (a
                                          # string), given through the file
                                          # server's devices descriptor (FS_DEVICES):
                                          # it; E_INVAL (a bad name), E_NOROOM (no
                                          # slot), E_FAULT (#297)
        .equ  IO_LOGNAME, -11             # logname(handle, name, n): names the
                                          # log an open of /dev/log writes: 1 to
                                          # LOG_NAME_MAX of a-z, 0-9, _ and -.
                                          # First, and once: 0; E_INVAL (a bad
                                          # name, or named already), E_FAULT
                                          # (sbin/logd, #333)
        .equ  IO_LOGSET, -12              # logset(handle, rules): the rules of
                                          # the log the handle names, from the
                                          # LOG_RULES trytes of words at the
                                          # (word-aligned) rules: 0; E_INVAL (not
                                          # named yet, or set already), E_FAULT.
                                          # Once a handle, as whoever is given it
                                          # may not; the log's, not the handle's:
                                          # the last set holds
        .equ  LR_SIZE,   0                # KiB current may take before it rotates
        .equ  LR_KEEP,   3                # rotated files kept
        .equ  LR_AGE,    6                # days a rotated file is kept, 0 for ever
        .equ  LR_CONSOLE, 9               # 1: the lines go to the console too
        .equ  LOG_RULES, 12               # trytes of the four words
        .equ  LOG_DEFAULT, -1             # in any of them: logd's own default
        .equ  LOG_NAME_MAX, 32            # characters in a log's name
        .equ  IO_FIRST,  -12              # the lowest IO_ operation

# Messages for servers (docs/kernel.md, Messages for servers). A message is four words, a2 to
# a5 as sent; a server answers each call with a reply of four words.
        .equ  SYS_CALL,  23               # send a2..a5 to process a1 and wait for
                                          # its reply: a0..a3 = the reply's words;
                                          # E_NOPROC (none, or it ended first), E_SELF
        .equ  SYS_RECEIVE, 24             # wait for a call: a0 = the caller,
                                          # a1..a4 = its words, a5 = its process
                                          # (the caller, unless it is a thread:
                                          # SYS_THREAD); or a0 = FROM_KERNEL,
                                          # a1 = NOTE_ENDED, a2 = a process or
                                          # thread that ended
        .equ  SYS_REPLY, 25               # answer the call of process a1 with a2..a5:
                                          # 0, E_NOPROC (it is not waiting for you)
        .equ  SYS_PASS,  69               # pass(pid, to, x, y): hand the call of
                                          # process a1, which you hold, to server
                                          # a2, as if a1 had called it, with
                                          # PASSED, your process, x and y as its
                                          # words: 0; E_NOPROC (a1 is not waiting
                                          # for you, or no server a2), E_SELF (a2
                                          # is you or the caller), and you still
                                          # hold the call
        .equ  SYS_CONOUT, 70              # conout(buffer, n): print the n trytes
                                          # at a1 on the console, whole, as the
                                          # kernel prints its own lines, but not
                                          # into its log. Only the console's
                                          # driver (consd): 0, E_PERM, E_INVAL
                                          # (n < 0), E_RANGE (outside the
                                          # caller's pages: nothing printed)
        .equ  PASSED,    -81              # a passed call's first word: below
                                          # every IO_ operation, so neither call
                                          # nor a descriptor can send it
        .assert PASSED < IO_FIRST, "a descriptor call could send PASSED"
        .equ  SYS_COPYIN, 26              # copy a4 trytes from a2 in process a1,
                                          # whose call you hold, to your a3: 0,
                                          # E_NOPROC, E_FAULT (not all in its memory
                                          # or yours)
        .equ  SYS_COPYOUT, 27             # copy a4 trytes from your a2 to a3 in
                                          # process a1: as copyin
        .equ  FROM_KERNEL, -1             # receive: no process sent this
        .equ  NOTE_ENDED, 0               # ... a process or thread ended, its number in a2
        .equ  NOTE_IRQ, 1                 # ... device source a2, which the
                                          # receiver drives, interrupted
        .equ  NOTE_CLOSED, 2              # ... no descriptor names handle a2 of
                                          # the receiver's any more
        .equ  NOTE_SIGNAL, 3              # ... process a2 notified the receiver
        .equ  NOTE_ALARM, 4               # ... the receiver's alarm went off
        .equ  NOTE_INTR, 5                # ... process a2, whose call the
                                          # receiver holds, has a caught signal
                                          # waiting: answer it, E_INTR if none of
                                          # it happened, or hold it on. A server
                                          # ignores a notice it does not know

# Server names (docs/kernel.md, Names). A server registers a name and the
# version of the protocol it speaks once it is ready to take calls; a
# client looks the name up to find its process number, and checks the
# version before it calls. The kernel drops a server's names when it
# ends. A name is a 0-terminated string of 1 to SRV_NAME_MAX code points.
        .equ  SYS_REGISTER, 28            # register(name, version): 0; E_EXIST
                                          # (another process has the name),
                                          # E_NOSPC (NSRV names are taken),
                                          # E_INVAL (version below 1, or an empty
                                          # name), E_NAMETOOLONG, E_FAULT. Again
                                          # with a name it has, a process changes
                                          # its version
        .equ  SYS_LOOKUP, 29              # lookup(name, how, pid): a0 = the
                                          # server's process number, a1 = its
                                          # version; or E_NOENT (with LOOKUP_NOW,
                                          # nobody has the name), E_NOPROC (with
                                          # LOOKUP_WHILE, process pid ended, or
                                          # never was, first), E_INVAL,
                                          # E_NAMETOOLONG, E_FAULT. With
                                          # LOOKUP_WAIT it sleeps until a server
                                          # registers the name; with LOOKUP_WHILE,
                                          # only while process pid lives (init,
                                          # for a server it started)
        .equ  LOOKUP_NOW, 0
        .equ  LOOKUP_WAIT, 1
        .equ  LOOKUP_WHILE, 2
        .equ  SRV_NAME_MAX, 8             # code points in a name; one is left for 0
        .equ  NSRV, 9                     # names the kernel keeps, a record each:
        .equ  SRV,          15            # a record of SRV trytes,
        .equ  SRV_NAME,     -1            # the name, zero-padded, SRV_NAME_MAX + 1
        .equ  SRV_VERSION,   9            # its version, 0 for an unused record,
        .equ  SRV_PID,      12            # and the server
        .assert SRV_NAME + SRV_NAME_MAX + 1 <= SRV_VERSION - 1, "a server name runs into SRV_VERSION's trytes"

        .equ  SYS_WINDOW, 30              # make block window a1, a zeroed page at
                                          # V_BLOCK + PAGE * a1, if the caller has
                                          # none there: 0, E_INVAL (no such
                                          # window), E_NOMEM

# Drivers (docs/kernel.md, Drivers). A driver is a process that owns a device:
# the device's registers are mapped into it, and its interrupts come to
# it as NOTE_IRQ notices from receive. Only a program from the kernel
# image may drive one: a device that moves memory by itself can write
# any page, kernel or not.
        .equ  SYS_DRIVE, 31               # drive(source): the caller owns device
                                          # source a1 from now on, its registers at
                                          # V_DEVICE + PAGE * (a1 - 1), until it
                                          # ends: 0; E_BUSY (another process drives
                                          # it), E_INVAL (no such source),
                                          # E_PERM (a program file, a thread)
        .equ  SYS_ARM, 32                 # arm(source): let source a1 interrupt
                                          # once; that interrupt masks it again and
                                          # becomes a NOTE_IRQ notice. 0; E_PERM (the
                                          # caller does not drive it). Arm only when
                                          # an interrupt is due, such as after
                                          # starting a command: while a source is
                                          # armed the kernel waits for it rather
                                          # than call the processes stuck
        .equ  SYS_PHYS, 33                # phys(address): a0 = the physical address
                                          # of the caller's address a1, for a device
                                          # to use; E_FAULT (not in its page or a
                                          # block window), E_PERM (it drives nothing)

# What the kernel can say about itself, for system tools (bin/dmesg,
# bin/uname, bin/uptime, bin/free). A buffer of words must be word-aligned
# and the caller's, on one page or across two (#256).
        .equ  SYS_LOG,   34               # log(buffer, n, from): copy the kernel's
                                          # log, from the a3-th code point it ever
                                          # printed (the oldest it still keeps, if
                                          # that one is gone), at most a2 of them,
                                          # to a1: a0 = how many, a1 = where the
                                          # next read starts; 0 once it has all.
                                          # E_INVAL (a2 negative), E_FAULT
        .equ  LOG_SIZE, PAGE              # code points the log keeps: the last
                                          # page's worth, in a page of its own
        .equ  SYS_INFO,  35               # info(buffer): the SI_ words at a1:
                                          # 0, E_FAULT
        .equ  SI_TIME,    0               # the clock, in ticks: its low word,
        .equ  SI_TICKS,   3               # timer interrupts taken since boot
        .equ  SI_PAGES,   6               # pages of memory the kernel uses
        .equ  SI_FREE,    9               # ... of them free
        .equ  SI_NPROC,  12               # slots in the process table
        .equ  SI_PROCS,  15               # ... of them in use, zombies included
        .equ  SI_HARTS,  18               # harts present
        .equ  SI_RELEASE, 20              # the kernel's version, as a string of
        .equ  RELEASE_MAX, 8              # at most RELEASE_MAX code points and 0,
                                          # in the trytes from SI_RELEASE
        .equ  SI_BOOTED, 30               # the time of day at boot, in Unix
                                          # seconds (SYS_CLOCK; SYS_STEPCLOCK moves
                                          # it too): uptime in real time is the
                                          # clock now less this
        .equ  SI_LOAD1,  33               # load averages: the processes ready or
        .equ  SI_LOAD5,  36               # running, averaged over 1, 5 and 15
        .equ  SI_LOAD15, 39               # minutes' worth of ticks, in LOAD_ONE
                                          # parts of one (Unix's load averages)
        .equ  SI_TIMEH,  42               # ... and SI_TIME's high word
        .equ  SYSINFO,   45               # trytes info fills, from SI_TIME - 1
        .equ  LOAD_ONE,  19683            # a load of one process, in SI_LOAD_ units
        .equ  LOAD_PERIOD, 5000000        # ticks between samples of the load: 5 s
                                          # at a microsecond a tick, as Unix's 5 s
        .equ  LOAD_EXP1, 18109            # each average keeps this share of itself
        .equ  LOAD_EXP5, 19358            # (in LOAD_ONE parts) at each sample:
        .equ  LOAD_EXP15, 19574           # LOAD_ONE * e^(-5 s / 1, 5, 15 min)

# Processes, for bin/ps, bin/top and bin/kill. A process's name is its
# program's, as Unix's comm: what spawnw's first argument names, without
# the directories, or for a program of the kernel image what it says
# with SYS_NAME, as each does as it starts.
        .equ  SYS_PROC,  36               # proc(pid, buffer): the PI_ words of
                                          # process or thread a1 at a2: 0,
                                          # E_NOPROC (no such process: a free
                                          # slot), E_FAULT
        .equ  PI_STATE,   0               # one of the ST_ values below
        .equ  PI_PARENT,  3               # its parent, or NO_PARENT
        .equ  PI_PAGES,   6               # pages it holds: its four, its image's
                                          # above its own, its stack's below it,
                                          # its block windows and its heap; 0
                                          # once ended
        .equ  PI_CPU,     9               # ticks it has run in user mode
        .equ  PI_NAME,   11               # its name: PROC_NAME trytes from here
        .equ  PROC_NAME,  9               # PROC_NAME_MAX code points and a 0
        .equ  PROC_NAME_MAX, 8
        .equ  PI_SIGMASK, 21              # the signals its own thread blocks
        .equ  PI_SIGIGN, 24               # and those its process ignores and
        .equ  PI_SIGCATCH, 27             # catches: sets, as NSIG says (consd's
                                          # SIGTTIN reads them)
        .equ  PI_TIME,   30               # the clock's low word as proc read
                                          # the words below. Ticks it has spent
        .equ  PI_SYS,    33               # running in the kernel (waiting for
                                          # its lock included),
        .equ  PI_READY,  36               # ready, waiting for a hart,
        .equ  PI_IDLE,   39               # waiting for work (receive, recv,
                                          # lookup),
        .equ  PI_CALL,   42               # waiting for its call's server,
        .equ  PI_FUTEX,  45               # in a futex or a join,
        .equ  PI_OTHER,  48               # and in any other state (sleep,
                                          # wait, stopped, loading). With PI_CPU
                                          # they are every tick since it began,
                                          # the state it is in up to PI_TIME.
        .equ  PI_LOCK,   51               # Of PI_SYS, the ticks it waited for
                                          # the kernel lock, each wait once it
                                          # ended: not one more share of its
                                          # time, a part of one
        .equ  PROCINFO,  54               # trytes proc fills, from PI_STATE - 1
        .assert PI_NAME + PROC_NAME <= PI_SIGMASK - 1, "the name runs into PI_SIGMASK"
        .assert PROCINFO == PI_LOCK + 2 - (PI_STATE - 1), "PROCINFO ends at PI_LOCK"
        .equ  SYS_NAME,  37               # name(string): name the caller after the
                                          # string at a1 (its last part after a /,
                                          # PROC_NAME_MAX code points of it): 0,
                                          # E_FAULT
        .equ  SYS_SLEEP, 38               # sleep(low, high): wait until the clock
                                          # reaches the time a1 (low word), a2
                                          # (high word): 0. Absolute, so a loop
                                          # that adds its period each time keeps
                                          # step (bin/top, bin/sleep)
        .equ  SYS_NOTIFY, 39              # notify(pid): tell process a1, without
                                          # waiting, that the caller wants its
                                          # attention: its receive gives a
                                          # NOTE_SIGNAL notice naming the caller,
                                          # once however often it was notified
                                          # since: 0, E_NOPROC, E_SELF
        .equ  SYS_ALARM, 40               # alarm(low, high, how): when the clock
                                          # reaches the time a1, a2 (as sleep's),
                                          # the caller's receive gives a
                                          # NOTE_ALARM notice (a3 =
                                          # ALARM_NOTICE), or its process gets
                                          # SIGALRM (ALARM_SIGNAL); a later alarm
                                          # replaces an earlier one, and a time
                                          # below 0 (NO_ALARM, high 0) cancels
                                          # it: 0, E_INVAL
        .equ  NO_ALARM, -1
        .equ  ALARM_NOTICE, 0             # alarm's a3: a NOTE_ALARM notice,
        .equ  ALARM_SIGNAL, 1             # or SIGALRM for the caller's process
        .equ  SYS_BRK,   41               # brk(end): make the caller's heap reach
                                          # end, in whole pages from its start,
                                          # the first tryte of the page after its
                                          # image's last; it never shrinks, and
                                          # end BRK_QUERY only asks: the break,
                                          # the first address past the heap (at
                                          # first, its start); E_INVAL (end below
                                          # its start or past USER_TOP), E_NOMEM
        .equ  BRK_QUERY, 0
        .equ  SYS_CLOCK, 42               # clock(): the time of day, from the
                                          # machine's real-time clock: a0 = whole
                                          # seconds since 1970-01-01 00:00:00 UTC
                                          # (Unix time; before 1970, negative),
                                          # a1 = microseconds past that second,
                                          # 0 to 999,999. It cannot fail. The
                                          # time of day jumps when it is stepped:
                                          # intervals take SYS_MONOTONIC
        .equ  SYS_STEPCLOCK, 43           # stepclock(seconds, micros): move the
                                          # time of day (SYS_CLOCK) by a1 seconds
                                          # and a2 microseconds, -999,999 to
                                          # 999,999, of the same sign as a1 (or
                                          # either when a1 is 0): 0; E_INVAL,
                                          # E_PERM (not a child of init: only the
                                          # servers and /etc/init's programs may).
                                          # The machine's clock stays as it is;
                                          # the kernel keeps the offset (sbin/ntpd)
        .equ  SYS_MONOTONIC, 53           # monotonic(): the machine's monotonic
                                          # clock, for intervals: a0 = whole
                                          # seconds since the machine started,
                                          # a1 = nanoseconds past that second, 0
                                          # to 999,999,999. Real time, steady,
                                          # never stepped (stepclock does not move
                                          # it); it cannot fail
        .equ  SYS_HARTINFO, 49            # hartinfo(hart, buffer): the HI_ words
                                          # of hart a1 at a2, one of the middle
                                          # nine (bin/top): 0, E_NOHART (absent,
                                          # or outside them), E_FAULT
        .equ  HI_TIME,    0               # the clock as the call read the rest,
        .equ  HI_STARTED, 3               # and when the kernel started it: low
                                          # words, HI_TIMEH and HI_STARTEDH the high
        .equ  HI_USER,    6               # ticks it has run processes in user mode
        .equ  HI_IDLE,    9               # ticks it has waited for work (idle);
                                          # the rest since HI_STARTED it was in
                                          # the kernel, or waiting for its lock
                                          # (HI_LOCK)
        .equ  HI_TIMEH,  12
        .equ  HI_STARTEDH, 15
        .equ  HI_LOCK,   18               # ticks it waited for the kernel's locks
                                          # (kernel/lock.s), the rest of what is not
                                          # user or idle being kernel work
        .equ  HARTINFO,  21               # trytes hartinfo fills, from HI_TIME - 1

# Threads (docs/kernel.md, Threads). A thread is a process-table slot of
# its own, with its own registers, state and messages, running in the
# address space of the process that started it, whose pages,
# descriptors, children and exit it shares. Its number is its slot's,
# like a process number: calls, sends and kills reach it by that.
# exit, a fault or a kill in any thread ends the whole process, every
# thread first; thread_exit ends one thread alone, and join gives its
# code to another thread of the process.
        .equ  SYS_THREAD, 44              # thread(entry, stack, arg, tp): start a
                                          # thread of the caller's process at
                                          # entry, with sp = stack, a0 = arg, tp =
                                          # tp and the caller's gp: its number;
                                          # E_NOSLOT
        .equ  SYS_TEXIT, 45               # thread_exit(code): end the calling
                                          # thread alone, for join; E_PERM in a
                                          # process's first thread, which ends
                                          # with exit (it returns nothing else)
        .equ  SYS_JOIN,  46               # join(tid, how): a0 = 0 and a1 = the
                                          # code thread tid gave thread_exit, once
                                          # it has; JOIN_WAIT waits for that,
                                          # JOIN_POLL gives E_BUSY instead.
                                          # E_NOCHILD (not another thread of the
                                          # caller's process, or another join had
                                          # it), E_INVAL (how, or the caller)
        .equ  JOIN_WAIT, 0
        .equ  JOIN_POLL, 1
        .equ  SYS_FUTEX, 47               # futex(address, op, value): a lock's
                                          # word at address. FUTEX_WAIT: sleep
                                          # there if the u32 there, four trytes
                                          # low byte first as Rust lays one out,
                                          # is value (taken as a u32), until a
                                          # FUTEX_WAKE: 0, E_AGAIN (it is not).
                                          # FUTEX_WAKE:
                                          # wake at most value threads of the
                                          # caller's process sleeping there: how
                                          # many. FUTEX_WAIT_WORD: as FUTEX_WAIT,
                                          # for the aligned word at address, as
                                          # a Tryst AtomicWord is, taken whole.
                                          # E_FAULT, E_INVAL
        .equ  FUTEX_WAIT, 0
        .equ  FUTEX_WAKE, 1
        .equ  FUTEX_WAIT_WORD, 2
        .equ  SYS_GETTID, 48              # a0 = the calling thread's number; a
                                          # process's first thread's is the
                                          # process's

# Signals (docs/kernel.md, Signals), numbered as Linux numbers them. A
# process has one set of pending signals and one action for each: its
# default (SIG_DFL: end the process, or for SIGCHLD nothing), SIG_IGN,
# or SIG_CATCH, which runs the process's signal entry with a0 = the
# signal and a1 = a SIGFRAME on the stack below sp, in whichever of its
# threads does not block it; the entry ends with sigreturn(frame). Each
# thread has its own mask of blocked signals. A thread blocked in a
# system call (not a server's held call) when a caught signal comes
# gets E_INTR from it, after the handler; trystd calls it again. A held
# call is not cut short: its server hears NOTE_INTR and answers it, as it
# does when the process stops (E_INTR then too: call again).
# SIGKILL cannot be caught, ignored or blocked. SIGFPE is the one fault
# that is a signal: a division by zero (CAUSE_DIV_ZERO) caught by the
# thread that divided runs its handler at once, with the frame's pc at
# the division; at its default, ignored or blocked, it is a fault.
        .equ  SIGHUP,   1
        .equ  SIGINT,   2                 # Ctrl-C, from the console server
        .equ  SIGQUIT,  3
        .equ  SIGFPE,   8                 # a division by zero (signal.tst, fault)
        .equ  SIGKILL,  9
        .equ  SIGUSR1, 10
        .equ  SIGUSR2, 12
        .equ  SIGPIPE, 13                 # a write to a pipe nobody reads
        .equ  SIGALRM, 14                 # an alarm set with ALARM_SIGNAL
        .equ  SIGTERM, 15                 # bin/kill's default
        .equ  SIGCHLD, 17                 # a child ended or stopped; ignored by
                                          # default
        .equ  SIGCONT, 18                 # go on, if stopped; ignored by default
        .equ  SIGSTOP, 19                 # stop: as SIGKILL, it cannot be caught,
                                          # ignored or blocked
        .equ  SIGTSTP, 20                 # stop: Ctrl-C's sibling, Ctrl-Z
        .equ  SIGTTIN, 21                 # stop: a background read of the console
        .equ  SIGTTOU, 22                 # stop (nothing sends it yet)
        .equ  NSIG,    31                 # signals are 1 to NSIG - 1: a set of
                                          # them is a word with bit 2^sig for each
        .equ  SYS_SIGACTION, 50           # sigaction(sig, action, entry): what
                                          # signal a1 does from now: SIG_DFL,
                                          # SIG_IGN or SIG_CATCH, which makes a3
                                          # the process's signal entry: the
                                          # action it had; E_INVAL (a1, a2, or
                                          # any but SIG_DFL for SIGKILL)
        .equ  SIG_DFL,   0
        .equ  SIG_IGN,   1
        .equ  SIG_CATCH, 2
        .equ  SYS_SIGMASK, 51             # sigmask(how, set): change the calling
                                          # thread's blocked set: SIG_BLOCK adds
                                          # a2, SIG_UNBLOCK takes it away,
                                          # SIG_SETMASK makes it a2: the set it
                                          # had; E_INVAL. SIGKILL stays unblocked
        .equ  SIG_BLOCK,   0
        .equ  SIG_UNBLOCK, 1
        .equ  SIG_SETMASK, 2
        .equ  SYS_SIGRETURN, 52           # sigreturn(frame): back from a signal's
                                          # entry to where the thread was, with
                                          # its registers and mask as the frame
                                          # at a1 keeps them; E_FAULT if it is not
                                          # word-aligned or not all in the
                                          # caller's memory
        # A signal frame, words from its address up: the registers as the
        # record keeps them (PCB_SP to PCB_T6, word k at PCB_ offset 3k),
        # then these.
        .equ  SF_PC,    81                # where the thread was
        .equ  SF_MASK,  84                # its blocked set
        .equ  SF_SIG,   SF_MASK + 3       # the signal
        .equ  SF_CAUSE, SF_SIG + 3        # for a fault (SIGFPE), the trap's
                                          # cause (stcause); 0 for one sent
        .equ  SF_TVAL,  SF_CAUSE + 3      # ... and its tval (stval): the
                                          # instruction word for cause 1 or 10,
                                          # else the address; 0 for one sent
        .equ  SIGFRAME, SF_TVAL + 3       # trytes in a frame

# The environment (docs/kernel.md, The environment): NAME=value strings a
# process passes on to the programs it starts. See ENV_MAX.
        .equ  SYS_ENVIRON, 54             # environ(address): make the block at
                                          # a1 the caller's environment, which
                                          # every process it starts from now on
                                          # gets a copy of: 0, E_FAULT (not all
                                          # in its memory), E_2BIG (no empty
                                          # string ends it within ENV_MAX)

# Job control (docs/kernel.md, Job control). A stopped process runs no
# thread until SIGCONT; a thread stops on its way back to user mode, so
# one blocked in a call stays blocked, and stops once the call ends.
# Every process is in a process group, named by its leader's number:
# a new process joins its parent's, unless the parent chose otherwise
# for its children (setpgrp with PGRP_CHILDREN), which is how the shell
# puts each job in a group of its own before any of it runs.
        .equ  SYS_WAITPID, 55             # waitpid(pid, options): wait, as
                                          # SYS_WAIT, but with WAIT_UNTRACED also
                                          # come back when child a1 stops: a0 =
                                          # WAIT_STOPPED, a1 = the signal; each
                                          # stop is reported once
        .equ  WAIT_UNTRACED, 1
        .equ  SYS_SETPGRP, 56             # setpgrp(pid, pgrp): put process a1, the
                                          # caller (or FOR_SELF) or a child of it,
                                          # in group a2: PGRP_NEW for one of its
                                          # own, led by it, or a group in which the
                                          # caller or one of its descendants is
                                          # already; with a1 = PGRP_CHILDREN, the
                                          # group the caller's next children join:
                                          # PGRP_NEW (each leads its own), a group
                                          # as above, or PGRP_SAME (the caller's,
                                          # as at first), and with a3 = 1 they
                                          # start held: stopped, though nobody is
                                          # told, until setpgrp(PGRP_RELEASE, g)
                                          # lets group g go (or SIGCONT); a stop
                                          # signal while held is a stop as any
                                          # other, which the release leaves: 0,
                                          # E_NOCHILD, E_PERM, E_INVAL
        .equ  PGRP_NEW, -1
        .equ  PGRP_SAME, -2
        .equ  PGRP_CHILDREN, -3
        .equ  PGRP_RELEASE, -4
        .equ  SYS_GETPGRP, 57             # getpgrp(pid): the group of process a1,
                                          # or the caller's (FOR_SELF): E_NOPROC
        .equ  SYS_KILLPG, 58              # killpg(pgrp, for, sig): send signal a3
                                          # to each process of group a1 that
                                          # descends from the caller (a2 =
                                          # FOR_SELF) or, for a driver, from
                                          # process a2, or with KILL_ANY each but
                                          # init: KILL_STOPPED if one stopped, else
                                          # KILL_CAUGHT if one went on, else 0
                                          # (each ends); E_NOPROC (no such
                                          # process), E_INVAL, E_PERM
        .equ  SYS_ORPHANED, 68            # orphaned(pgrp): 1 if group a1 is
                                          # orphaned, no process of it with a
                                          # living parent outside it to continue
                                          # it (consd answers its background read
                                          # E_IO), else 0; E_NOPROC (an empty
                                          # group), E_INVAL
        .equ  SYS_RANDOM, 63              # random(): a0 = 32 random bits, 0 to
                                          # 2^32 - 1, from the machine's entropy
                                          # source (detrytus platform.md), for
                                          # keys (trystd::random); cannot fail
        .equ  SYS_LOADW, 64               # loadw(pid, window): give process a1,
                                          # which the caller's spawnw left waiting
                                          # for the rest of its image
                                          # (ST_LOADING), the next part of it: the
                                          # program file's next trytes, from the
                                          # first of block window a2 on through
                                          # the windows after it the caller has,
                                          # as many as the image still needs. How
                                          # many it still needs after that: 0, and
                                          # it has started; E_NOPROC (no such
                                          # process waits for the caller), E_INVAL
                                          # (no window a2). a2 = LOADW_ABANDON
                                          # instead gives it up: it ends, killed,
                                          # as nobody's child (its slot goes back
                                          # at once; wait on it is E_NOCHILD): 0
        .equ  LOADW_ABANDON, -1           # loadw: end the child, not load it

# Users (docs/kernel.md, Users). Each process has a real, an effective
# and a saved user id, the same three group ids, and up to NGROUPS
# supplementary groups; a new process starts with its parent's, so
# init and everything it starts are root (ROOT_UID), until a login
# program changes its own and starts a shell. The effective ids are the
# ones that count: for files (the file server asks with getcred) and for
# kill. Names for the numbers are in /etc/passwd and /etc/group, which
# the kernel never reads.
        .equ  SYS_GETCRED, 59             # getcred(pid, buffer): the CR_ words
                                          # of process a1, or the caller's
                                          # (FOR_SELF), at the (word-aligned)
                                          # buffer a2: 0, E_NOPROC, E_FAULT
        .equ  CR_RUID,    0               # its real user id,
        .equ  CR_EUID,    3               # its effective one,
        .equ  CR_SUID,    6               # and its saved one,
        .equ  CR_RGID,    9               # the same three for its group,
        .equ  CR_EGID,   12
        .equ  CR_SGID,   15
        .equ  CR_NGROUPS, 18              # how many supplementary groups,
        .equ  CR_GROUPS, 21               # and they, a word each
        .equ  NGROUPS,    9               # supplementary groups a process may have
        .equ  CRED,      CR_GROUPS + 3 * NGROUPS   # trytes getcred fills,
                                          # from CR_RUID - 1
        .equ  SYS_SETUID, 60              # setuid(ruid, euid, suid): change the
                                          # caller's user ids, KEEP_ID to leave
                                          # one: an effective root may name any,
                                          # anyone else only ids among its three:
                                          # 0, E_PERM, E_INVAL (negative)
        .equ  SYS_SETGID, 61              # setgid(rgid, egid, sgid): as setuid,
                                          # for the group ids (root: effective
                                          # user id ROOT_UID)
        .equ  SYS_SETGROUPS, 62           # setgroups(buffer, n): the caller's
                                          # supplementary groups, the n words at
                                          # the (word-aligned) buffer: 0, E_PERM
                                          # (not root), E_INVAL (n above NGROUPS,
                                          # or a negative id), E_FAULT
        .equ  ROOT_UID,   0               # the user every check lets through
        .equ  ROOT_GID,   0
        .equ  KEEP_ID,   -1               # setuid, setgid, spawnw, spawnas, chown:
                                          # leave it
# spawnas starts a program file as a user and a group: a setgid program,
# or one both setuid and setgid. spawnw has no register left for the
# group (a1 to a5 are taken, and a Rust helper has no a6), and packing
# it into a5 beside the user would cap both ids at half a word while
# setuid, setgid and chown take any non-negative word: a file's owner
# could then name an id its program could not run as. So the ids are a
# record in the caller's memory, as getcred's buffer is. It names the
# real ids too, so that a root supervisor can start a daemon as its own
# user without changing its own real id around the call: a child left
# with real id 0 could setuid back to root, and while the supervisor's
# real id was the daemon's, the daemon could kill it.
        .equ  SYS_SPAWNAS, 65             # spawnas(window, for, args, n, ids): as
                                          # spawnw, a1 to a4 and its results,
                                          # but a5 is the address of a
                                          # word-aligned RA_ record in the
                                          # caller's memory: the ids the child
                                          # runs as, effective and saved, then
                                          # real, each KEEP_ID to leave the
                                          # parent's (the supplementary groups
                                          # stay the parent's); the caller's
                                          # own ids never change. After
                                          # spawnw's errors: E_FAULT (the record
                                          # not aligned or not all the caller's),
                                          # E_INVAL (an id below KEEP_ID), E_PERM
                                          # (an id named, by a caller whose
                                          # effective user is not root); then
                                          # nothing has started. With several
                                          # fields wrong the error is the first
                                          # offending field's, in the order
                                          # RA_UID, RA_GID, RA_RUID, RA_RGID,
                                          # E_INVAL or E_PERM as that field
                                          # earns: not a precedence by class
        .equ  RA_UID,     0               # the user id to run as, effective
                                          # and saved,
        .equ  RA_GID,     3               # and the group id,
        .equ  RA_RUID,    6               # the real user id,
        .equ  RA_RGID,    9               # and the real group id
        .equ  RUNAS,      RA_RGID + 3     # trytes spawnas reads, from RA_UID - 1

# Files (docs/filesystem.md) come from the file server, which registers
# as "fs" with protocol FS_PROTOCOL; a program looks it up once, and
# treats a missing server, or another version, as no filesystem. A file
# call is a call to it with the FS_ operation in a2 and the
# arguments in a3..a5, and the reply's first word is the result. A path
# is a 0-terminated string in the caller's memory, from the root with or
# without a leading /. Each fails with E_NOFS (no disk, no filesystem on
# it, or no file server), E_IO (the disk refused a block, or holds
# nonsense), and those taking a path or buffer with E_FAULT (it is not all
# in the caller's page or a block window it has).
#
# An open file is a kernel descriptor (Descriptors, above), so it is
# read and written with SYS_READ and SYS_WRITE, sought with IO_LSEEK and
# listed with IO_READDIR (SYS_IOCALL), and closed with SYS_CLOSE; a child
# inherits it. As descriptor calls: read(buffer, n): how many (0 at the
# end; never past the end of a block), E_BADF (not open for reading),
# E_ISDIR, E_INVAL. write(buffer, n): how many (never past the end of a
# block), E_BADF (not open for writing), E_INVAL, E_NOSPC, E_FBIG.
# lseek(offset, whence): the new position, E_INVAL. readdir(buffer): the
# next entry's inode, its name to the buffer (NAME_MAX + 1 trytes); 0 at
# the end; E_NOTDIR.
        .equ  FS_PROTOCOL, 5              # the calls below, as they are now: a
                                          # change a client would misread moves it on
                                          # (4: the B-tree, its times and owners;
                                          # 5: umask, and a mode for open and mkdir)
        .equ  FS_OPEN,    0               # open(path, flags, mode): the caller's lowest
                                          # free descriptor, E_NOENT, E_NOTDIR,
                                          # E_NAMETOOLONG, E_MFILE (no descriptor
                                          # free, or NFILE files open), E_INVAL,
                                          # E_ISDIR (a directory, to write);
                                          # with O_CREAT also E_NOSPC; a file it
                                          # makes has mode (0 to MODE_MAX, else
                                          # E_INVAL, checked only then) less the
                                          # umask
        # 1 to 4 were close, read, lseek and readdir: descriptor calls now
        .equ  FS_STAT,    5               # stat(path, buffer): 0, the ST_ words at
                                          # the (word-aligned) buffer; as open fails
        .equ  FS_SPAWN,   6               # spawnf(path, args, n): starts the
                                          # program file as the caller's child,
                                          # with the n trytes of arguments at args
                                          # in the caller's memory: as spawnw, and
                                          # E_NOEXEC for no program, as open fails
        # 7 was write
        .equ  FS_UNLINK,  8               # unlink(path): 0, E_ISDIR, E_BUSY (open),
                                          # E_INVAL (. or ..), as open fails
        .equ  FS_MKDIR,   9               # mkdir(path, mode): 0, E_EXIST, E_NOSPC,
                                          # E_INVAL (a mode outside 0 to MODE_MAX);
                                          # the directory has mode less the umask
        .equ  FS_RMDIR,  10               # rmdir(path): 0, E_NOTEMPTY, E_NOTDIR,
                                          # E_BUSY (open, or the root), E_INVAL
        .equ  FS_CHDIR,  11               # chdir(path): 0, E_NOTDIR, as open fails.
                                          # A path not starting with / starts there
        .equ  FS_GETCWD, 12               # getcwd(buffer, n): the path of the current
                                          # directory, ended with 0, at the buffer:
                                          # its length, E_NOROOM (n too small),
                                          # E_NAMETOOLONG, E_FAULT
        .equ  FS_STATFS, 13               # statfs(buffer): how full the disk is,
                                          # as the SF_ words at the (word-aligned)
                                          # buffer: 0, E_FAULT (bin/df)
        .equ  SF_BLOCKS,  0               # blocks in the filesystem,
        .equ  SF_BFREE,   3               # ... of them an ordinary change can use:
                                          # free less the reserve, floored at 0
                                          # (held ones are not free)
        .equ  SF_INODES,  6               # inodes: those in use and SF_IFREE,
        .equ  SF_IFREE,   9               # as many more as the SF_BFREE blocks' leaves
                                          # would hold (INODES_PER_BLOCK each)
        .equ  INODES_PER_BLOCK, 344       # inode items a node's room holds
        .equ  STATFS,    12               # trytes statfs fills, from SF_BLOCKS - 1
        .equ  FS_RENAME, 14               # rename(from, to): 0; what from names
                                          # takes the name to, replacing a file of
                                          # that name: E_BUSY (that file is open,
                                          # or from is the root), E_ISDIR (to is a
                                          # directory), E_EXIST (from is a
                                          # directory and to exists, or to is the
                                          # root), E_INVAL (. or .., or a directory
                                          # into itself), E_NOSPC, as open fails
        .equ  FS_UTIMES, 15               # utimes(path, times): set its access and
                                          # modification times from the four words
                                          # at the (word-aligned) times: seconds and
                                          # nanoseconds each, the nanoseconds
                                          # UTIME_NOW for now or UTIME_OMIT to leave
                                          # it; its change time becomes now: 0,
                                          # E_INVAL, E_FAULT, as open fails
        .equ  UTIME_NOW, -1
        .equ  UTIME_OMIT, -2
        .equ  FS_CHMOD,  16               # chmod(path, mode): its permissions,
                                          # 0 to MODE_MAX: 0, E_INVAL, as open fails
        .equ  FS_CHOWN,  17               # chown(path, uid, gid): its owner and
                                          # group, KEEP_ID to leave one: 0, E_INVAL
                                          # (negative), as open fails
        .equ  FS_UMASK,  18               # umask(mask): the caller's process's file
                                          # creation mask becomes mask, 0 to
                                          # UMASK_MAX, or stays when it is KEEP_ID
                                          # (a read): the previous mask, E_INVAL.
                                          # A child of spawnf inherits it
        .equ  FS_SPAWNAS, 19              # spawnfas(path, how): spawnf, with the
                                          # SA_ words of the (word-aligned) record
                                          # at how: the arguments, their length,
                                          # and at SA_RUNAS the ids the child runs
                                          # as, the kernel's RA_ record (SYS_SPAWNAS):
                                          # user and group, effective and saved,
                                          # then real, each KEEP_ID to leave the
                                          # caller's. A record because spawnf's
                                          # call has no word left. A setuid file
                                          # still runs as its owner, a setgid one
                                          # in its group. As spawnf fails, and
                                          # E_FAULT (the record), E_INVAL (an id
                                          # below KEEP_ID), E_PERM (an id from a
                                          # caller whose effective user is not
                                          # root), all before anything starts
        .equ  SA_ARGS,    0               # spawnfas: the arguments' address,
        .equ  SA_N,       3               # ... their length in trytes,
        .equ  SA_RUNAS,   6               # ... and an RA_ record of the ids
        .equ  SPAWNAS,    SA_RUNAS + RUNAS # trytes spawnfas reads, from SA_ARGS - 1
        .equ  FS_BLOCK,  20               # block(block, buffer): block's trytes, read
                                          # from the disk (not the server's cache),
                                          # to the page-sized buffer centred at
                                          # buffer: 0, as a disk call fails, and
                                          # E_PERM (a caller whose effective user is
                                          # not root). For sbin/fsck, since only
                                          # the file server has the disk
        .equ  FS_DEVICES, 21              # devices(): the devices descriptor, for
                                          # granting names in /dev (IO_GRANT),
                                          # making /dev first if it is missing:
                                          # it; E_PERM to any process but the
                                          # file server's parent (init), and after
                                          # the first (#297)
        .equ  FS_NOPS,   22               # how many FS_ operations there are
        .equ  UMASK_DEFAULT, 18           # 0o022: what a process starts with (a
                                          # child of spawn, which is not spawnf)
        .equ  UMASK_MAX, 511              # 0o777: the permission bits a mask holds
        .equ  MODE_OPEN, 438              # 0o666: the mode a caller with no opinion
                                          # gives open when it creates
        .equ  MODE_MKDIR, 511             # 0o777: the same for mkdir
        .equ  PATH_MAX, 243               # trytes a path may have, its 0 not counted

# Blocks come from the disk server, which registers as "disk" with
# protocol DISK_PROTOCOL, and only through its one descriptor: DK_OPEN,
# which it answers only for its parent, init, gives the caller it as its
# lowest free descriptor. Init keeps it as DISK_FD, marked FD_NOINHERIT,
# and lets only the file server inherit it, so only the file server
# reads and writes the disk (docs/kernel.md, The disk). Every other
# call, and DK_OPEN from any other process, is E_PERM. A disk call is a
# descriptor call (SYS_IOCALL) on it: IO_READ or IO_WRITE, the block in
# x, and in y the centre of a page-sized buffer in the caller's memory,
# a block window's address, V_BLOCK + PAGE * k. The answer is 0, or
# E_NOBLOCK (no such block, or no disk), E_IO (the disk refused it),
# E_FAULT (the buffer is not all in the caller's memory), E_BADF (not
# the disk's handle) or E_INVAL (another IO_ operation).
        .equ  DISK_PROTOCOL, 2            # 2: a descriptor, init's to give
        .equ  DK_OPEN,    0               # open(): the disk's descriptor
        .equ  DISK_HANDLE, 0              # the disk server's one handle
        .equ  DISK_FD,    NDESC - 1       # where init and the file server keep it

# The console comes from the console server, which registers as
# "console" with protocol CONSOLE_PROTOCOL and drives SRC_CONSOLE. A
# console call is a call to it with the CN_ operation in a2 and the
# arguments in a3 and a4; the reply's first word is the result. The
# kernel still prints its own messages, and SYS_PUTC and SYS_PUTS, to the
# console directly: they are its log.
        .equ  CONSOLE_PROTOCOL, 1
        .equ  CN_GETC,    0               # getc(): the next code point typed,
                                          # waiting for one, or GETC_NONE when
                                          # none will come, or E_INTR when a
                                          # caught signal or a stop ended the
                                          # wait: call again; E_IO from the
                                          # background with SIGTTIN ignored or
                                          # blocked (tryst/consd/lib.tst)
        .equ  CN_WRITE,   1               # write(buffer, n): print n trytes from
                                          # the caller's memory: n; E_INVAL; or
                                          # if part of the buffer is not the
                                          # caller's, how many were printed
                                          # before it, E_FAULT if none were
        .equ  CN_FOREGROUND, 2            # foreground(pid): give the console to
                                          # child pid of the caller, so that Ctrl-C
                                          # sends it SIGINT and Ctrl-Z SIGTSTP, or
                                          # to nobody with NO_FOREGROUND: 0,
                                          # E_INVAL. A pid that leads its process
                                          # group stands for the whole group: each
                                          # member is signalled, and a member of
                                          # another group that reads the console
                                          # meanwhile gets SIGTTIN. The server
                                          # takes it back when the process ends
                                          # (a group's leader: when the one that
                                          # named it ends)
        .equ  CN_KEYS,    4               # keys(pid): as foreground, but Ctrl-C
                                          # and Ctrl-Z are read as keys: the shell
                                          # at its prompt

# Frames come from the network server, which registers as "net" with
# protocol NET_PROTOCOL and drives SRC_NET. Anyone may ask its address
# (NT_ADDRESS, a call); frames pass only through its one descriptor,
# which NT_OPEN gives to its parent, init, and to no other process. Init
# keeps it as NET_FD, marked FD_NOINHERIT, and lets only the IP server
# inherit it, so only the IP server sends and reads frames
# (docs/kernel.md, The network). Any other call, and NT_OPEN from any
# other process, is E_PERM. A frame in the caller's memory is octets, one
# per tryte, from the Ethernet header on. As descriptor calls
# (SYS_IOCALL), on NET_HANDLE (E_BADF for another):
# write(frame, n), IO_WRITE: put n octets on the wire, waiting until they
# have left: 0; E_INVAL (n outside FRAME_MIN to FRAME_MAX), E_FAULT,
# E_IO (no link, or an octet that is not one).
# read(buffer, size), IO_READ: the next frame to arrive, waiting for
# one: its length; E_INVAL (size below FRAME_MAX, so that every frame
# fits), E_FAULT (the frame stays for the next read), E_IO (no link).
# listen(), IO_LISTEN: make the caller the listener, in place of any
# other: 0. For each frame that waits with no read for it, the server
# notifies the listener (SYS_NOTIFY) once, and keeps the frame for its
# next read. Another IO_ operation is E_INVAL.
        .equ  NET_PROTOCOL, 3             # 3: a descriptor, init's to give
        .equ  NT_OPEN,    0               # open(): the network's descriptor
        .equ  NT_ADDRESS, 2               # address(): 0, then the interface's
                                          # address in the reply's next two words,
                                          # 24 bits each, high half first
        .equ  NET_HANDLE, 0               # the network server's one handle
        .equ  NET_FD,     NDESC - 2       # where init and the IP server keep it
        .equ  DEV_FD,     NDESC - 3       # where a device's server keeps the
                                          # grant init gave it for its name (#297)
        .equ  DEVICES_FD, NDESC - 4       # where init keeps the file server's
                                          # devices descriptor (FS_DEVICES), which
                                          # no child inherits (#297)
        .equ  CN_OPEN,    3               # open(): give the caller a descriptor
                                          # for the console: its lowest free one,
                                          # E_MFILE
        .equ  CONSOLE_HANDLE, 0           # the console's one handle, for IO_READ,
                                          # IO_WRITE and IO_WINSIZE (E_BADF for
                                          # another)

# Packets come from the IP server, which registers as "ip" with protocol
# IP_PROTOCOL and reaches the wire through the network server. A call to
# it has the IP_ operation in a2 and the arguments in a3 to a5; the
# reply's first word is the result. An address is a word: a.b.c.d is
# a * 2^24 + b * 2^16 + c * 2^8 + d.
        .equ  IP_PROTOCOL, 4
        .equ  DATAGRAM_MAX, 1472          # the most data a datagram carries:
                                          # Ethernet's longest frame, 1,514, less
                                          # its header (FRAME_MIN), the shortest
                                          # IPv4 header and the UDP header; a
                                          # longer one that comes is dropped
        .assert DATAGRAM_MAX <= FRAME_MAX - FRAME_MIN - 20 - 8, "DATAGRAM_MAX is more than the longest frame carries"
        .equ  IP_PING,    0               # ping(address, seq, wait): send an ICMP
                                          # echo request numbered seq (0 to
                                          # 65535) and wait up to wait rounds
                                          # for its reply: the rounds it took;
                                          # E_TIMEDOUT, E_NOROUTE, E_BUSY, E_IO
                                          # (no link), E_INVAL
        .equ  IP_ADDRESS, 1               # address(): 0, then the server's
                                          # address, its prefix length and the
                                          # gateway (0 for none)
        .equ  IP_CONFIG,  2               # config(address, prefix, gateway): set
                                          # them: 0; E_INVAL
        .equ  IP_BIND,    3               # bind(port): give the caller UDP port
                                          # port (1 to 65535), or with 0 a free
                                          # one, in place of any it had: the port;
                                          # E_BUSY (another process has it), E_INVAL
        .equ  IP_SEND,    4               # send(buffer, n): send the datagram at
                                          # buffer, n octets: the address and port
                                          # it goes to (4 and 2 octets), then up to
                                          # DATAGRAM_MAX of data, from its port:
                                          # 0; E_INVAL (no port, n out of range),
                                          # E_FAULT, E_NOROUTE, E_TIMEDOUT (ARP had
                                          # no answer), E_BUSY, E_IO (no link, or
                                          # data that is not octets, which the
                                          # network device refuses)
        .equ  IP_RECEIVE, 5               # receive(buffer, size, wait): the next
                                          # datagram to the caller's port, as send
                                          # takes one but with the sender's address
                                          # and port, waiting up to wait ticks (0
                                          # for ever): its length; E_TIMEDOUT,
                                          # E_INVAL (no port, or size below
                                          # DATAGRAM_MAX + 6, so that every
                                          # datagram fits), E_FAULT (the datagram
                                          # stays for the next receive)
        .equ  IP_CONNECT, 6               # connect(address, port): open a TCP
                                          # connection, waiting for the handshake:
                                          # its descriptor; E_REFUSED, E_TIMEDOUT,
                                          # E_NOROUTE, E_NOSPC (no entry free that
                                          # a listener has not reserved, or the
                                          # server's heap cannot grow for a new
                                          # one's buffers), E_MFILE (no
                                          # descriptor free: nothing sent), E_INVAL,
                                          # E_IO
        .equ  IP_LISTEN,  7               # listen(port, limit): take connections
                                          # to TCP port port (1 to 65535) for the
                                          # caller, in place of any it listened on;
                                          # 0 stops (and ignores limit): 0. limit is
                                          # the most connections the port may hold
                                          # at once, accepted or not, and the number
                                          # ipd keeps for it; 0 is LISTEN_DEFAULT.
                                          # Stopping, or the caller's end, frees it.
                                          # E_BUSY (another process listens there),
                                          # E_INVAL (a negative limit), E_NOSPC (the
                                          # limits of all listeners would pass the
                                          # NTCP - UNRESERVED entries that may be
                                          # reserved: nothing changes)
        .equ  NTCP, 32                    # TCP connections ipd holds at once, in
                                          # use, waiting to be accepted or closing
        .equ  LISTEN_DEFAULT, 4           # listen: the limit when it is 0
        .equ  UNRESERVED, 4               # listen: entries no limit may cover, for
                                          # outgoing connections and the echo service
        .equ  IP_ACCEPT,  8               # accept(): wait for a connection to the
                                          # port the caller listens on: a0 = its
                                          # descriptor, a1 = the other end's address,
                                          # a2 its port; E_INVAL (not listening),
                                          # E_MFILE (no descriptor free: the
                                          # connection waits for a later accept)
        .equ  IP_NAMESERVER, 9            # nameserver(address): the address of
                                          # the name server that resolvers ask,
                                          # 10.0.0.3 until set (0 for none), as
                                          # it was; with address 0 or more, set
                                          # it to that, and with NS_KEEP leave
                                          # it: E_INVAL (2^32 or more)
        .equ  NS_KEEP,   -1               # nameserver: only say what it is
# A connection is a descriptor: IO_READ waits for data and gives 0 once
# the other end has closed; IO_WRITE waits until all n octets are queued
# to send. Either is E_RESET once the other end reset the connection, or
# E_TIMEDOUT once it stopped answering. Closing the last descriptor
# closes the connection, after what was written has been delivered.
# What is written must be octets: ipd queues and copies trytes as they
# are, the network device refuses a frame holding one that is not an
# octet, and so every segment carrying it fails and is sent again until
# the writer gets E_TIMEDOUT.

# Pipes come from the pipe server, which registers as "pipe" with
# protocol PIPE_PROTOCOL. Its ends are descriptors: IO_READ waits for
# something to read, and gives 0 once every write end has closed;
# IO_WRITE waits until all n trytes are in, and is E_PIPE once every
# read end has closed.
        .equ  PIPE_PROTOCOL, 1
        .equ  PP_PIPE,    0               # pipe(): a0 = a read end's descriptor,
                                          # a1 = its write end's; E_NOSPC (every
                                          # pipe in use), E_MFILE (fewer than two
                                          # descriptors free: neither given, no
                                          # pipe taken)

        .equ  E_NOCALL,  -1               # no system call with that number
        .equ  E_FULL,    -1               # send: the receiver's mailbox is full
        .equ  E_NOPROC,  -2               # send: no such process
        .equ  E_RANGE,   -2               # puts: the address is outside the process
        .equ  E_SELF,    -3               # call: a process cannot call itself
        .equ  E_NOSLOT,  -1               # spawn: the process table is full
        .equ  E_NOPROG,  -2               # spawn: no such program; spawnw: no
                                          # window, or no program in it
        .equ  E_NOMEM,   -3               # spawn: not enough free pages
        .equ  GETC_NONE, -1               # console getc: no more input; any negative
                                          # but E_INTR (call again) means none
        .equ  E_NOCHILD, -2               # wait: not a child of the caller
        .equ  E_NOHART,  -2               # hartinfo: no such hart running the kernel
        .equ  E_NOBLOCK, -2               # disk calls: no such block, or no disk
        .equ  E_NOFS,    -4               # files: no disk, no filesystem on it, or
                                          # no file server
        .equ  E_NOENT,   -5               # no such file or directory
        .equ  E_NOTDIR,  -6               # a name on the path is not a directory;
                                          # readdir: not a directory
        .equ  E_ISDIR,   -7               # read: a directory
        .equ  E_BADF,    -8               # no such open descriptor
        .equ  E_MFILE,   -9               # open: every descriptor is in use
        .equ  E_INVAL,  -10               # a flag, count or position out of range
        .equ  E_NAMETOOLONG, -11          # a name past NAME_MAX, or a path past
                                          # PATH_MAX
        .equ  E_FAULT,  -12               # a path or buffer outside the caller;
                                          # copyin, copyout: outside either process
        .equ  E_NOEXEC, -13               # spawnf: not a program file
        .equ  E_IO,     -14               # the disk refused (disk calls, files);
                                          # the console, to a background reader
                                          # that ignores or blocks SIGTTIN
        .equ  E_EXIST,  -15               # mkdir, register: the name is taken
        .equ  E_NOSPC,  -16               # no free block (beyond the reserve for a call
                                          # that does not free space) or inode, or a
                                          # full directory
        .equ  E_NOTEMPTY, -17             # rmdir: it holds more than . and ..
        .equ  E_FBIG,   -18               # write: past a file's last block
        .equ  E_BUSY,   -19               # unlink, rmdir: a process has it open,
                                          # or it is one's current directory;
                                          # drive: the source has a driver;
                                          # ping: another is under way
        .equ  E_NOROOM, -20               # getcwd: the buffer is too small
                                          # (Unix's ERANGE; E_RANGE is puts')
        .equ  E_PERM,   -21               # drive, arm, phys: not allowed
        .equ  E_PIPE,   -22               # pipe write: no read end is open
        .equ  E_TIMEDOUT, -23             # ping: no reply in time
        .equ  E_NOROUTE, -24              # ping: off the network, and no gateway
        .equ  E_REFUSED, -25              # connect: nothing listens on that port
        .equ  E_RESET,  -26               # a connection: the other end reset it
        .equ  E_AGAIN,  -27               # futex: the word is not what was given
        .equ  E_INTR,   -28               # a call a caught signal interrupted
        .equ  E_2BIG,   -29               # environ, spawn: the environment block
                                          # runs past ENV_MAX
        .equ  E_ACCES,  -30               # files: the permissions do not allow it

        .equ  O_RDONLY, 0                 # open: the access mode is the flags mod
        .equ  O_WRONLY, 1                 # 3. Add any of O_CREAT (make a file not
        .equ  O_RDWR,   2                 # there), O_TRUNC (empty a file opened for
        .equ  O_CREAT,  3                 # writing) and O_APPEND (write at its end,
        .equ  O_TRUNC,  9                 # each time): ternary digits of 0 or 1,
        .equ  O_APPEND, 27                # so they add as Unix flags OR together
        .equ  NFILE, 216                  # files the file server keeps open, a
        .equ  FD,           9             # record each, its handle the index:
                                          # three words each,
        .equ  FD_INO,       0             # the inode, NO_INO when closed,
        .equ  FD_POS,       3             # the position, in trytes,
        .equ  FD_FLAGS,     6             # and what open was given
        .equ  SEEK_SET, 0                 # lseek: from the start,
        .equ  SEEK_CUR, 1                 # from where it is,
        .equ  SEEK_END, 2                 # from the end
        .equ  ST_INO,   0                 # stat: the inode number, its type
        .equ  ST_TYPE,  3                 # (T_FILE or T_DIR), links and size in
        .equ  ST_LINKS, 6                 # trytes, a word each from the
        .equ  ST_SIZE,  9                 # (word-aligned) address given;
        .equ  ST_MODE, 12                 # its permissions (0o777 bits),
        .equ  ST_UID,  15                 # owner,
        .equ  ST_GID,  18                 # and group;
        .equ  ST_ATIME, 21                # when it was last read, written,
        .equ  ST_MTIME, 27                # changed in any way and made: two
        .equ  ST_CTIME, 33                # words each, seconds since 1970 and
        .equ  ST_BTIME, 39                # nanoseconds;
        .equ  ST_BLOCKS, 45               # and the disk blocks its data takes
        .equ  STAT,    48                 # trytes stat fills, from ST_INO - 1

# How a child ended, as wait returns it in a0. An exit code can be any
# word, so it comes back in a1, apart from the status; the sign of a0
# tells failure, exit and fault apart.
        .equ  WAIT_EXITED,  0             # a1 = the code it gave exit
        .equ  WAIT_FAULTED, 1             # a1 = the trap cause that ended it
        .equ  WAIT_KILLED,  2             # a1 = the signal that ended it
        .equ  WAIT_STOPPED, 3             # it has stopped (SYS_WAITPID with
                                          # WAIT_UNTRACED): a1 = the signal
# The exit code of a Rust panic or abort, in programs and servers alike
# (lib/tryst-rust.s, abort), as Rust's own.
        .equ  RUST_PANIC, 101

# --- the process table ---------------------------------------------------------
# One record per process, in words. Register r is saved at 3 * (r + 13), so
# sp (r-13) is at 0 and t6 (r13) at 78; r0 has a slot that is never used.

        .equ  NPROC, 243
        .equ  PCB_SP,      0              # saved sp
        .equ  PCB_TP,      6              # saved tp
        .equ  PCB_GP,      9              # saved gp
        .equ  PCB_A0,     42              # saved a0: system-call number and result
        .equ  PCB_A1,     45
        .equ  PCB_A2,     48
        .equ  PCB_A3,     51
        .equ  PCB_A4,     54
        .equ  PCB_A5,     57
        .equ  PCB_PC,     81
        .equ  PCB_PTBR,   84
        .equ  PCB_STATE,  87              # one of the ST_ values
        .equ  PCB_MAIL,   90              # a waiting message
        .equ  PCB_FULL,   93              # 1 when PCB_MAIL holds one
        .equ  PCB_ROOTPG, 96              # the four pages the process owns
        .equ  PCB_MIDPG,  99
        .equ  PCB_LEAFPG, 102
        .equ  PCB_USERPG, 105
        .equ  PCB_HART,   108             # the hart running it (see resume)
        .equ  PCB_PARENT, 111             # the process that spawned it, or NO_PARENT
        .equ  PCB_PEER,   114             # whom it calls, while ST_CALL or ST_REPLY
        .equ  PCB_KILLED, 117             # 1 once killed: it ends the next time
                                          # the kernel would run it
        .equ  PCB_FILE,   120             # 1 if it runs a program file: it may
                                          # not drive a device
        .equ  PCB_IRQS,   122             # NSRC trytes, 122 and 123 (in the word at
                                          # 123): 1 at PCB_IRQS + s - 1 when source
                                          # s, which it drives, has interrupted
                                          # since receive last told it
        .equ  PCB_NOTE_NEXT, 126          # the turn receive looks at first, 0
                                          # to 2 (ipc.tst, take_notice): the
                                          # one after the turn that gave last
        .equ  PCB_RETRY,  129             # 1: run its system call again when it
                                          # next runs (ipc.tst wakes a server so)
        .equ  PCB_PENDING, 135            # 1 when a notice may wait for receive
                                          # (PCB_IRQS, PCB_RANG, PCB_CLOSED,
                                          # PCB_SIGNALS, PCB_NOTES, PCB_INTRS):
                                          # 0 lets it skip looking (Proc::rouse
                                          # sets it)
        .equ  PCB_CALLERS, 138            # how many processes wait in ST_CALL
                                          # for it: 0 lets receive skip looking
        # 141 to 156 were its block windows' pages (PCB_WINS, below, now);
        # threads use them (docs/kernel.md, Threads):
        .equ  PCB_SPACE,  141             # the process whose address space,
                                          # descriptors and children it has: its
                                          # own number, or a thread's process's.
                                          # Every field below is the process's
        .equ  PCB_THREADS, 144            # how many of its threads have not ended
        .equ  PCB_ENDING, 147             # 1 once it is ending: it goes after the
                                          # last of its threads (ST_DYING)
        .equ  PCB_HOW,    150             # ... and how, for its parent's wait,
        .equ  PCB_CODE,   153             # as saved a0 and a1 say
        .equ  PCB_TEXIT,  156             # a thread's own: 1 when it ends alone,
                                          # by thread_exit
        .equ  NWIN,         9             # block windows: window k is at V_BLOCK + PAGE * k
        .equ  V_DEVICE, V_BLOCK + NWIN * PAGE   # a driver's device registers,
                                          # past its windows: source s's at
                                          # V_DEVICE + PAGE * (s - 1)
        .equ  STACK_LEAF, NWIN + NSRC + 1 - LEAF_HALF   # the lowest leaf entry a
                                          # stack may grow to: all above the device
                                          # pages but one, left unmapped as a guard
        .equ  V_STACK_LOW, V_USER + PAGE * STACK_LEAF - 9841   # its first tryte
        .equ  FS_STACK_PAGES, 1           # the stack pages below its own the file
                                          # server maps at boot (servers/fsd/fsd.s,
                                          # fs_main), and tools/server.py fits its
                                          # deepest chain of calls in: a page taken
                                          # while it serves could be one the kernel
                                          # has not got, which ends it with the call
                                          # half done
        .equ  IP_STACK_PAGES, 1           # and the IP server's, as the file
                                          # server's (servers/ipd/ipd.s, ip_main)
        .equ  IP_SENDER_STACK, 729        # trytes of its sender thread's stack,
                                          # from its heap (tryst/ipd/tx.tst):
                                          # tools/server.py checks the thread's
                                          # deepest chain of calls fits
        .equ  PCB_HEAP,   132             # pages of heap it has (brk), from leaf
                                          # entry PCB_IMAGE on: those entries say
                                          # which
        .equ  PCB_SERVES, 159             # 1 once it has called receive: it is told
                                          # of every process that ends (of its
                                          # children's, it is told from the start)
        # 161 to 188 were PCB_NOTES, which outgrew them (below)
        .equ  PCB_CALL_LO, 162            # while PCB_CALLERS > 0, every process
        .equ  PCB_CALL_HI, 165            # waiting in ST_CALL for it is in a
                                          # slot from PCB_CALL_LO to PCB_CALL_HI:
                                          # call sets both to the caller's slot
                                          # when there was none, else widens them
                                          # to take it in, and receive walks only
                                          # those slots (ipc.tst), all of them if
                                          # it finds nobody to take there and not
                                          # every caller counted is among them; a
                                          # caller whose process is stopped or
                                          # held is in them and counted, but not
                                          # taken
        .equ  PCB_INTR,   168             # a thread's own: 1 once a caught
                                          # signal or a stop found it in a held
                                          # call (ST_REPLY) and its PCB_PEER was
                                          # told (signal.tst, mark_held), until
                                          # that server's receive looks
                                          # (NOTE_INTR)
        .equ  PCB_INTRS,  171             # 1 when a NOTE_INTR may wait: some
                                          # caller of its has PCB_INTR set
        .equ  PCB_SLICE,  174             # a thread's own: when its slice ends,
                                          # set when pick dispatches it (sched.s)
                                          # and armed by each resume until the
                                          # next: the low word, PCB_SLICEH the high
        .equ  PCB_RESV,   177             # a thread's own: how many descriptors
                                          # are reserved for its held call and not
                                          # yet filled (desc.tst): the reply walks
                                          # its table only when this is not 0
        .equ  PCB_SLICEH, 180             # PCB_SLICE's high word
        .equ  PCB_ALARMH, 183             # PCB_ALARM's high word
        .equ  PCB_NFLAGS, 186             # how many of its PCB_CLOSED,
                                          # PCB_SIGNALS and PCB_NOTES flags are
                                          # set (Proc::flag_on and flag_off, and
                                          # receive as it takes one): 0 lets
                                          # receive skip walking them
        .equ  PCB_TURN,   189             # receive: the caller it took last
        .equ  PCB_DESCS,  192             # NDESC descriptors, three words each: the
                                          # server plus 1 (0 for none), the handle
                                          # and its flags (FD_NOINHERIT or 0)
        .equ  DESC,         9             # trytes per descriptor
        .equ  PCB_CLOSED, PCB_DESCS + NDESC * DESC - 1   # NHANDLE trytes (in
                                          # the words from PCB_CLOSED + 1): 1 for
                                          # each of its handles that no descriptor
                                          # has named since receive last told it
        .equ  PCB_CPU,    PCB_CLOSED + NHANDLE + 1   # ticks it has run in user
                                          # mode (the time CSR, ktrap adds them)
        .equ  PCB_RAN,    PCB_CPU + 3     # time when it last started to run (resume),
                                          # 0 once ktrap has counted the stretch
        .equ  PCB_NAME,   PCB_RAN + 2     # its name, PROC_NAME trytes, 0-padded:
                                          # the last part of argv[0] (spawnw) or
                                          # what it gave SYS_NAME; empty if neither
        .equ  PCB_ALARM,  PCB_NAME + PROC_NAME + 1   # when its alarm goes off,
                                          # the low word (PCB_ALARMH the high), or
                                          # both 0 for none (alarm stores 1 for 0)
        .equ  PCB_RANG,   PCB_ALARM + 3   # 1 once it has gone off, until receive
                                          # tells it
        .equ  PCB_SIGNALS, PCB_RANG + 2   # NPROC trytes (in the words from
                                          # PCB_RANG + 3): 1 for each process that
                                          # has notified it since receive last told it
        .equ  PCB_NOTES,  PCB_SIGNALS + NPROC   # NPROC trytes (in the words
                                          # from PCB_NOTES + 1): 1 for each process
                                          # that has ended since receive last told it
        .equ  PCB_IMAGE,  PCB_NOTES + NPROC + 1   # the pages its image takes,
                                          # its own and those above it: leaf
                                          # entries 0 to PCB_IMAGE - 1
        .equ  PCB_MAPPED, PCB_IMAGE + 3   # the pages its leaf table maps that
                                          # are its own: image, stack, windows
                                          # and heap
        .equ  PCB_LOADER, PCB_MAPPED + 3  # while ST_LOADING: the process giving
                                          # it the rest of its image (SYS_LOADW),
        .equ  PCB_LOADED, PCB_LOADER + 3  # ... how many trytes it has so far,
        .equ  PCB_IMGSIZE, PCB_LOADED + 3 # ... and how many it takes in all
        .equ  PCB_STACK,  PCB_IMGSIZE + 3 # the pages of stack it has below its
                                          # own: leaf entries -1 to -PCB_STACK,
                                          # mapped as the stack reaches them
        .equ  PCB_SIGMASK, PCB_STACK + 3  # the signals it blocks
        .equ  PCB_SIGNOTE, PCB_SIGMASK + 3   # 1 when a signal may be there for
                                          # it to take: resume looks (signal.tst)
        .equ  PCB_SIGALRM, PCB_SIGNOTE + 3   # its alarm's how (ALARM_SIGNAL)
        # A process's own, in its first thread's record:
        .equ  PCB_SIGPEND, PCB_SIGALRM + 3   # the signals sent and not yet taken
        .equ  PCB_SIGCATCH, PCB_SIGPEND + 3  # those it catches (SIG_CATCH)
        .equ  PCB_SIGIGN, PCB_SIGCATCH + 3   # those it ignores (SIG_IGN)
        .equ  PCB_SIGENTRY, PCB_SIGIGN + 3   # where caught signals run
        .equ  PCB_ENVP,   PCB_SIGENTRY + 3   # where its environment block is,
                                          # in its memory (environ; spawn puts it at the top of its stack)
        .equ  PCB_PGRP,   PCB_ENVP + 3    # its process group
        .equ  PCB_CPGRP,  PCB_PGRP + 3    # the group its children join: 0 its
                                          # own, 1 each a new one, g + 2 group g
        .equ  PCB_CHELD,  PCB_CPGRP + 3   # 1: its children start stopped
        .equ  PCB_HELD,   PCB_CHELD + 3   # 1 while held, as it started
        .equ  PCB_STOP,   PCB_HELD + 3    # the signal that stopped it, or 0
        .equ  PCB_STOPWAIT, PCB_STOP + 3  # 1 while that stop is for waitpid to
                                          # report
        .equ  PCB_RUID,   PCB_STOPWAIT + 3   # its user ids: real,
        .equ  PCB_EUID,   PCB_RUID + 3    # effective,
        .equ  PCB_SUID,   PCB_EUID + 3    # and saved (SYS_SETUID)
        .equ  PCB_RGID,   PCB_SUID + 3    # its group ids, the same
        .equ  PCB_EGID,   PCB_RGID + 3
        .equ  PCB_SGID,   PCB_EGID + 3
        .equ  PCB_NGROUPS, PCB_SGID + 3   # how many supplementary groups,
        .equ  PCB_GROUPS, PCB_NGROUPS + 3 # and they, NGROUPS words
        # A server's own, in its process's record, whichever thread gave them:
        .equ  PCB_REFS,   PCB_GROUPS + 3 * NGROUPS   # NHANDLE words: how many
                                          # descriptors, in every process, name
                                          # each of its handles (desc.tst); at 0
                                          # it gets NOTE_CLOSED
        .equ  PCB_NAMED,  PCB_REFS + 3 * NHANDLE   # ... and how many in all
        .equ  PCB_LISTED, PCB_NAMED + 3   # 1 while on the sleepers' list
                                          # (sched.tst)
        .equ  PCB_QUEUED, PCB_LISTED + 3  # 1 while on the run queue (sched.tst)
# Where its time went, for proc's PI_ words (proc.tst, Proc::enter): the
# ticks it spent in each kind of state, each added when it leaves the
# state. One word each, as PCB_CPU: past +H27 after some 44 days.
        .equ  PCB_SINCE,  PCB_QUEUED + 3  # the clock's low word when it entered
                                          # its state, 0 until its first
        .equ  PCB_TRUN,   PCB_SINCE + 3   # ST_RUNNING: PCB_CPU of it in user mode
        .equ  PCB_TREADY, PCB_TRUN + 3    # ST_READY
        .equ  PCB_TIDLE,  PCB_TREADY + 3  # waiting for work: ST_RECEIVE,
                                          # ST_RECV and ST_LOOKUP
        .equ  PCB_TCALL,  PCB_TIDLE + 3   # its call waiting: ST_CALL and ST_REPLY
        .equ  PCB_TFUTEX, PCB_TCALL + 3   # ST_FUTEX and ST_JOIN
        .equ  PCB_TOTHER, PCB_TFUTEX + 3  # every other state
        .equ  PCB_TLOCK,  PCB_TOTHER + 3  # of PCB_TRUN, the ticks it waited for
                                          # the kernel lock: ktrap adds each wait
                                          # once it holds the lock (lock.s)
        .equ  PCB_PINNED, PCB_TLOCK + 3   # 1 while its server copies to or from
                                          # it without the kernel lock (ipc.tst)
        .equ  PCB_GONE,   PCB_PINNED + 3  # 1 from the start of its burial: no
                                          # call, send or notice reaches it
                                          # (wait.tst, bury; Proc::lives)
        .equ  PCB_CALLING, PCB_GONE + 2   # its calling set: tryte c is 1 while
                                          # process c waits in ST_CALL for it
                                          # (proc.tst, Proc::mark_calling),
                                          # from the first tryte of the word
                                          # after PCB_GONE's
        .equ  PCB_FLOCK,  PCB_CALLING + NPROC + 1 # F[x], its futex waits'
                                          # lock (thread.tst), in a process's
                                          # record; with PCB_DLOCK and
                                          # PCB_LOCK the three words claim
                                          # leaves (spawn.tst)
        .equ  PCB_DLOCK,  PCB_FLOCK + 3   # D[x], its descriptors' lock
                                          # (desc.tst), in a process's record
        .equ  PCB_LOCK,   PCB_DLOCK + 3   # P[x], its lock (kernel/lock.s,
                                          # ptake): the hart that holds it, as
                                          # every lock word; the record's last
                                          # word
        .equ  PCB_SIZE,   PCB_LOCK + 3
        .assert (PCB_RUID - CR_RUID == PCB_EGID - CR_EGID) * (PCB_RUID - CR_RUID == PCB_GROUPS - CR_GROUPS), "getcred copies the record's ids in CR_ order"
        .assert PCB_SIZE % 3 == 0, "PCB_SIZE is not whole words"
        .assert (PCB_NOTES + 1) % 3 == 0, "receive reads PCB_NOTES a word at a time"
        .assert (PCB_SIGNALS + 1) % 3 == 0, "receive reads PCB_SIGNALS a word at a time"
        .assert (NPROC % 3 == 0) * (NHANDLE % 3 == 0), "receive reads PCB_NOTES and PCB_CLOSED a word at a time"
        .assert PCB_IRQS + NSRC <= 125, "PCB_IRQS runs into PCB_NOTE_NEXT's word"
        .assert (PCB_CALLING + 1) % 3 == 0, "PCB_CALLING starts mid-word"
        .equ  PAGES_PER_PROCESS, 4

        .equ  ST_EXITED, 0                # also: a free slot
        .equ  ST_READY,  1                # waiting for a hart
        .equ  ST_RUNNING, 2               # on a hart, or in the kernel for it
        .equ  ST_RECV,   -1               # blocked in SYS_RECV
        .equ  ST_WAIT,   -2               # blocked in SYS_WAIT, for the child in
                                          # its saved a1
        .equ  ST_ZOMBIE, -3               # ended; holds how (saved a0, a1) until
                                          # its parent waits for it
        .equ  ST_FUTEX,  -4               # blocked in FUTEX_WAIT or _WORD, at its saved a1
                                          # (-4 was ST_GETC, the kernel's console)
        .equ  ST_JOIN,   -5               # blocked in SYS_JOIN, for the thread in
                                          # its saved a1 (-5 was ST_DISK)
        .equ  ST_DYING,  -6               # a process that has ended and waits for
                                          # its threads to go, before its pages do
        .equ  ST_CALL,   -7               # its call waits for PCB_PEER to receive it
        .equ  ST_REPLY,  -8               # PCB_PEER has received its call: waits
                                          # for the reply
        .equ  ST_RECEIVE, -9              # blocked in SYS_RECEIVE
        .equ  ST_LOOKUP, -10              # blocked in SYS_LOOKUP, waiting
        .equ  ST_SLEEP,  -11              # blocked in SYS_SLEEP, until the time in
                                          # its saved a1 (low) and a2 (high)
        .equ  ST_STOPPED, -12             # its process is stopped (PCB_STOP): it
                                          # runs again at SIGCONT
        .equ  ST_LOADING, -13             # spawnw has made it, and its image is
                                          # still coming (SYS_LOADW): it starts
                                          # once the whole image is in
        .equ  NO_FOREGROUND, -1           # CN_FOREGROUND: the console is nobody's
        .equ  NO_PARENT, -1               # PCB_PARENT of init and of orphans:
                                          # process numbers are never negative

# Time (docs/kernel.md, The time of day): sbin/ntpd registers as "ntp"
# with protocol NTP_PROTOCOL once it runs, and sbin/ntpctl asks it.
        .equ  NTP_PROTOCOL, 1
        .equ  NTP_STATUS, 0               # status(buffer, size): ntpd's state as
                                          # text, lines of words (docs/kernel.md),
                                          # at most size trytes of it copied to
                                          # buffer: how many; E_FAULT

# Services (docs/kernel.md, Services): sbin/svcd registers as "svc" with
# protocol SVC_PROTOCOL once its first services are started, and
# sbin/svctl asks it. Any call but SVC_STATUS is for a caller whose
# effective user is root: E_PERM for the rest.
        .equ  SVC_PROTOCOL, 1
        .equ  SVC_STATUS, 0               # status(buffer, size): a line per
                                          # service, NAME STATE LISTED PID RESTARTS LAST,
                                          # at most size trytes of the text copied
                                          # to buffer: the whole text's length, so
                                          # a reply above size is a cut one; E_FAULT
        .equ  SVC_START, 1                # start(name, length): the service
                                          # NAME, name's trytes copied in: 0 (it
                                          # is running, or was already);
                                          # E_INVAL (not a name), E_FAULT (not in
                                          # your memory), E_NOENT, E_PERM; E_BUSY
                                          # (it is stopping, and will end
                                          # stopped: ask again once it has);
                                          # SVC_NOSTART plus an error number (the
                                          # start left it failed, as spawn or
                                          # E_2BIG, the environment, said)
        .equ  SVC_STOP, 2                 # stop(name, length): as start, but
                                          # never E_BUSY or SVC_NOSTART
        .equ  SVC_RESTART, 3              # restart(name, length): as start, but
                                          # never E_BUSY (a stopping one is started
                                          # again once it has ended); SVC_NOSTART
                                          # too only when it was not running
        .equ  SVC_RELOAD, 4               # reload(name, length): as stop; E_INVAL
                                          # too if it is not running
        .equ  SVC_REREAD, 5               # reread(): svcd reads /etc/svc.d again: 0;
                                          # E_PERM
        .equ  SVC_NOSTART, -100           # a start that failed answers this plus
                                          # its error (-101 and below), outside
                                          # every E_ so that a missing program,
                                          # which spawn says is E_NOENT, is not
                                          # taken for a service that does not exist

# --- the filesystem (docs/filesystem.md) ----------------------------------------
# Blocks 0 and 1 are the two superblocks; every other block is free, a
# node of the B-tree that holds every inode, directory entry and extent,
# or a file's data. Where a program's block window addresses a block,
# offsets are in trytes from its centre: memory is centred (detrytus isa.md 5.2),
# so a block's words sit at -9840, -9837, ..., 9840, and its trytes run
# from -9841 to 9841. The superblocks' and nodes' fields after the boot
# record are numbered in words instead, from the block's first (word 0
# at BLOCK_W0, word k at BLOCK_W0 + 3 * k), as tryfs reads them
# (crates/tryfs, and tryst/tryfs, the port the file server runs).

        .equ  BLOCK_W0, -9840             # a block's first word
        .equ  BLOCK_T0, -9841             # ... and its first tryte, where
                                          # a file's data starts
        .equ  BLOCK_WORDS, 6561           # words in a block
        .equ  FS_HEAD_MAGIC, BLOCK_W0     # word 0: FS_MAGIC
        .equ  FS_HEAD_VERSION, BLOCK_W0 + 3   # word 1: FS_VERSION
        .equ  FS_HEAD_BLOCKS, BLOCK_W0 + 6    # word 2: blocks in the filesystem
        .equ  FS_MAGIC, 20261121          # any word but 0: a blank disk is not one
        # Words 3 to 8: detrytus' boot record (its docs/platform.md, Booting
        # from a disk): the blocks holding the kernel's image, which the
        # boot ROM loads into RAM pages from BOOT_PAGE and starts at
        # BOOT_ENTRY. A disk without BOOT_MAGIC does not boot.
        .equ  FS_HEAD_BOOT, BLOCK_W0 + 9  # word 3: BOOT_MAGIC
        .equ  BOOT_MAGIC, 20261128
        .equ  BOOT_FIRST, BLOCK_W0 + 12   # word 4: the image's first block
        .equ  BOOT_COUNT, BLOCK_W0 + 15   # word 5: how many blocks it has
        .equ  BOOT_PAGE, BLOCK_W0 + 18    # word 6: the page its first goes to
        .equ  BOOT_ENTRY, BLOCK_W0 + 21   # word 7: where it starts: FW_BOOT
        .equ  FS_VERSION, 6               # 1: a FAT, 2: an inode table, 3: a B-tree,
                                          # 4: two superblocks and a root table,
                                          # 5: data copied on write, each extent's
                                          # birth and sums, 6: small files inline
        .equ  FS_SUPERS, 2                # superblocks, blocks 0 and 1: a commit
                                          # writes the one that is not the newest
        .equ  FS_MAX_BLOCKS, 19683        # blocks a filesystem may have
        # The reserve: blocks only a call that frees space (unlink, rmdir, a
        # truncation, a rename replacing a file) or moves an access time may
        # take, so that a full disk can still be emptied. The worst such call
        # is a rename replacing a file: 7 records (both directories' inodes
        # and entries, the replaced inode and its extents, the moved inode),
        # its extents over 2 leaves, so 8 leaves' paths. Growth alone does
        # not reach four levels: that takes more than 31,752 leaves (a root
        # of 252 children of 126 each), more than the disk has, if nodes stay
        # at least half full. They need not: delete removes an emptied node
        # and collapses a one-child root but never merges, so churn can leave
        # sparse inner nodes and reach four levels on few live blocks. At
        # four levels the worst call takes 8 x 3 + the shared root = 25
        # blocks, rounded up to 3^3 = 27; five levels need far more churn
        # than a disk's life gives. Measured 2026-12-02 on format 5 and
        # again on format 6, with the same figures for the same calls (the
        # format 4 figures of the same day were within one block of these,
        # and its worst call was the same, but they were taken on 2,187
        # blocks without the full-extent file, so the two are not like for
        # like), re-runnable: the
        # tryfs test in crates/tryfs/src/reserve_tests.rs
        # every_call_that_frees_space_fits_the_reserve_on_a_three_level_tree
        # asserts each call's peak is at most RESERVE_BLOCKS. A peak is the
        # fewest free blocks the call succeeds with, the rest taken: what
        # its copies allocate before the commit gives back what it frees.
        # On 7,000 blocks, a three-level tree of
        # 59-code-point names in two directories: a rename replacing a file
        # of 1,000 one-block extents (over two leaves) from the other
        # directory 9, the same replacing a file of 400 full extents (12
        # blocks each, over 3 leaves) 9, an unlink of an empty file 6, of
        # the 400 full extents 6, of 400 one-block extents 6, rmdir 5, a
        # truncation of the 1,000-extent file 4 and of the full-extent one
        # 4, an access time 3; and, format 6, of a file inline at
        # INLINE_MAX trytes, an unlink 5, a truncation 3 and a rename
        # replacing it 8, since its value lives in a leaf and freeing it
        # copies that leaf's path, no data block. A third leaf of extents
        # did not raise the worst call; that a freeing call walks one
        # leaf's path at a time is read from free_data, not measured.
        # (The 2026-12-01 first measurement was in a scratch copy not
        # kept; its figures are dropped, not carried.)
        .equ  RESERVE_BLOCKS, 27
        # But at most blocks / RESERVE_SHARE, so a disk below 27 blocks, the
        # 3-block minimum among them, keeps no reserve and fills to its last
        # block; 243 blocks keep 9, a two-level tree's worst call (8 leaves
        # and the root).
        .equ  RESERVE_SHARE, 27
        .equ  SB_SEQ,      9              # superblock word 9: the commit that wrote
                                          # it, counting up
        .equ  SB_NEXT_INO, 10             # the next inode number to hand out
        .equ  SB_INODES,  11              # inodes in use
        .equ  SB_SUM,     12              # the sum (FS_SUM) of words 0 to SB_WORDS - 1,
                                          # this word counted as 0
        .equ  SB_TABLE,   13              # the root table starts here: ROOT_MAX entries
                                          # of RT_WORDS words, entry 0 the live tree

# A node of the tree: a header, then items packed one after another in
# key order, each its key's length and its value's in words, its key,
# its value. A leaf's items are the filesystem's records; an inner
# node's say which node holds keys from theirs on: each value is a
# child, its block and its sum (CH_BLOCK, CH_SUM), and the first item's
# covers every key below the second's.
        .equ  NODE_MAGIC, 20261130        # node word 0
        .equ  N_LEVEL,  1                 # 0 for a leaf, its children's + 1 above
        .equ  N_COUNT,  2                 # items in it
        .equ  N_USED,   3                 # words its items take, from N_ITEMS
        .equ  N_SEQ,    4                 # the commit that wrote it
        .equ  N_SUM,    5                 # the sum of its header and items, this word
                                          # counted as 0
        .equ  N_ITEMS,  9                 # the first item's first word
        .equ  IT_KLEN,  0                 # an item's words: its key's length,
        .equ  IT_VLEN,  1                 # its value's,
        .equ  IT_KEY,   2                 # and its key, then its value
        .equ  FS_SUM_RADIX, 2             # a sum: s = s * 2 + w, word by word,
                                          # from 0, kept within a word
        .equ  CH_BLOCK, 0                 # an inner node's item value: the child's
                                          # block,
        .equ  CH_SUM, 1                   # and its sum (N_SUM), so a read of the
                                          # child can tell it is the one written
        .equ  CHILD_WORDS, 2              # words of an inner node's item value
# Keys compare word by word, a shorter key first when one is the start
# of the other: every key starts with an inode number and a kind, so
# each inode's records sit together, its own record first.
        .equ  K_INODE, -1                 # [ino, K_INODE]: the inode
        .equ  K_DIRENT, 0                 # [dir, K_DIRENT, name...]: an entry
        .equ  K_EXTENT, 1                 # [ino, K_EXTENT, end]: file blocks up to end
        .equ  K_INLINE, 2                 # [ino, K_INLINE]: a small file's trytes, three
                                          # to a word as a block holds them, in place
                                          # of extents: a file has one or the other
        .equ  KEY_MAX,  22                # words in the longest key, a dirent's
        .equ  NAME_MAX, 60                # code points in a name; one is left for 0
        .equ  NAME_WORDS, 20              # words a name packs into: 3 code points
                                          # each, the first the most significant
        .equ  IN_TYPE,  0                 # an inode's words: T_FILE or T_DIR,
        .equ  IN_MODE,  1                 # its permissions, as Unix's 0o777 bits,
        .equ  IN_UID,   2                 # its owner,
        .equ  IN_GID,   3                 # and group,
        .equ  IN_LINKS, 4                 # names it has (a directory: 2 + subdirectories),
        .equ  IN_SIZE,  5                 # its size, in trytes,
        .equ  IN_ATIME, 6                 # when it was last read,
        .equ  IN_MTIME, 8                 # written,
        .equ  IN_CTIME, 10                # changed in any way,
        .equ  IN_BTIME, 12                # and made: a time is two words,
                                          # seconds since 1970 and nanoseconds
        .equ  IN_PARENT, 14               # a directory's parent (the root's is itself)
        .equ  INODE_WORDS, 15
        .equ  DE_INO,   0                 # an entry's words: the inode it names,
        .equ  DE_TYPE,  1                 # and that inode's type
        .equ  DIRENT_WORDS, 2
        .equ  EX_START, 0                 # an extent's words: its first block,
        .equ  EX_LEN,   1                 # how many, ending at file block end - 1,
        .equ  EX_BIRTH, 2                 # the commit its first block was written in,
        .equ  EX_SUMS,  3                 # and a sum per block, block i's at EX_SUMS + i
        .equ  EXT_MAX,  12                # blocks in an extent: EX_SUMS + EXT_MAX is
                                          # INODE_WORDS, the longest value but an
                                          # inline one, which fits tree::Item's words
                                          # on the file server's stack, where a leaf
                                          # holds over 300 such items
        .equ  INLINE_MAX, 2187            # trytes a file may keep inline (3^7): its
                                          # value is 729 words, so an inline item is
                                          # under an eighth of a leaf's room and a leaf
                                          # holds at least eight; read and written in
                                          # place in the leaf, never through an Item.
                                          # It covers 10 of the 71 files of a make
                                          # BLOCKS=243 disk, /etc's text and two small
                                          # programs (measured 2026-12-02 with the host
                                          # tool), which saves their 10 blocks
# The root table, in a superblock from SB_TABLE: one entry per tree, as
# many as ROOT_MAX, and entries never move, so an index names one for
# good. Entry 0 is the live filesystem; room for more is the table's
# purpose (a block's word k is at BLOCK_W0 + 3 * k, as above).
        .equ  RT_KIND, 0                  # an entry's words: RT_NONE or RT_LIVE,
        .equ  RT_ROOT, 1                  # the tree's root node (a block),
        .equ  RT_SUM, 2                   # that node's sum (N_SUM),
        .equ  RT_ORIGIN, 3                # the index of the entry it was made from,
        .equ  RT_BASE, 4                  # the commit it was made at,
        .equ  RT_ATTACH, 5                # the inode it is attached to,
        .equ  RT_TIME, 6                  # when it was made: two words, seconds
                                          # since 1970 and nanoseconds,
        .equ  RT_OWNER, 8                 # who made it,
        .equ  RT_NAME, 9                  # and its name, NAME_WORDS words packed
                                          # as a directory entry's name is
        .equ  RT_WORDS, RT_NAME + NAME_WORDS   # words an entry takes
        .equ  ROOT_MAX, 81                # entries a root table holds
        .equ  RT_NONE, 0                  # an entry that is not in use
        .equ  RT_LIVE, 1                  # one that is
        .equ  SB_ROOT, SB_TABLE + RT_ROOT # the live tree's root node: entry 0's
        .equ  SB_WORDS, SB_TABLE + ROOT_MAX * RT_WORDS   # words a superblock uses
        .equ  NO_BLOCK, 0                 # a data block that is not there: it
                                          # reads as zeros (block 0 never is one)
        .equ  T_FILE, 1                   # a regular file
        .equ  T_DIR, 2                    # a directory
        .equ  T_DEV, 3                    # a device in /dev, which its server
                                          # registered; on no disk (#297)
        .equ  ROOT_INO, 1                 # the root directory, /
        .equ  NO_INO, 0
        .equ  MODE_FILE, 420              # the permissions the host tool gives a
                                          # file: 0o644
        .equ  MODE_DIR, 493               # ... and a directory's (mkfs's root
                                          # too): 0o755 (a running process's are
                                          # what it asks, less its umask)
        .equ  MODE_PROGRAM, 493           # ... and a program file's, as tools/fs.py
                                          # puts one: 0o755, anyone may run it
        .equ  MODE_MAX, 4095              # permission bits there are: 0o7777
        .equ  MODE_SETUID, 2048           # 0o4000: a program runs as its owner
        .equ  MODE_SETGID, 1024           # 0o2000: a program runs in its file's
                                          # group; a directory passes its group
                                          # on to what is made in it
        .equ  MODE_STICKY, 512            # 0o1000: in a directory, only a file's
                                          # owner (or the directory's, or root)
                                          # may remove or rename it
        .equ  MAY_READ,   4               # the permission bits of one class
        .equ  MAY_WRITE,  2               # (owner 0o700, group 0o070, others
        .equ  MAY_EXEC,   1               # 0o007), each class's lowest digit

# A program file: EXEC_MAGIC, the image's size, then the program's image,
# as assembled to run from V_USER (its first word there, so its first
# tryte at V_USER - 1). The file runs on through as many blocks as it
# needs, of any number: its image may take every page from V_USER up
# that the heap does not. The caller of spawnw reads as many of them as
# it has windows for into consecutive block windows; spawnw makes the
# process with every page its image takes, zeroed, and copies in what
# the windows hold. If that is not all of it, the process waits
# (ST_LOADING) while its caller reads the next blocks into its windows
# and hands them over with SYS_LOADW, and starts once it has the last.
# The magic word's low tryte, its first, is negative, which no text
# file's first tryte is.
        .equ  EXEC_MAGIC, -20261125       # word 0 of a program file's first block
        .equ  EXEC_SIZE, BLOCK_W0 + 3     # word 1: the image's size, in trytes
        .equ  EXEC_IMAGE, BLOCK_W0 + 6    # word 2: the image's first word
        .equ  EXEC_HEAD, 6                # trytes before the image
        .equ  EXEC_ONE, PAGE - EXEC_HEAD  # ... and what one block holds
        .equ  EXEC_LOW, 9843              # trytes of it in the process's own page,
                                          # from V_USER - 1 to the page's top

# A program's arguments (spawnw). The parent gives a block of strings,
# each ended by a 0 (the last may end at the block's end instead): the
# shell gives the command's words, the command first, as Unix's argv.
# spawn copies them to the top of the child's stack, below its
# environment, with a word per argument holding its address and a 0
# word after them (argv) below those, and starts it with a0 = how many
# (argc), a1 = argv and a2 = the environment, and sp below all of it:
# as Unix's exec lays out a new stack.
        .equ  ARG_MAX, 59049              # trytes of arguments, their 0s included

# A program's environment. Its block is NAME=value strings, each ended by
# a 0, and an empty string after the last, so an empty environment is a
# single 0. Every spawn copies the parent's (the one PCB_ENVP names in the
# parent's memory: so the file server's spawnw gives its client's) to the
# top of the child's stack, just below USER_SP, and makes that the
# child's own, so a program that never calls environ passes on what it
# got. A process with no parent, as init, starts with an empty one.
        .equ  ENV_MAX, 59049              # trytes of environment, every 0 included
