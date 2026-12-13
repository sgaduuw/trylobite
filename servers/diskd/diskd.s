# The disk server: the block device's driver, as a process. It drives
# source SRC_DISK (SYS_DRIVE), so the device's registers are mapped into
# it and its interrupts come to it as notices, and registers as "disk",
# protocol DISK_PROTOCOL, before it takes its first call.
#
# Who may call it: only a holder of its one descriptor, which DK_OPEN
# gives to its parent and to no other process. The parent is init, which
# lets only the file server inherit it (include/layout.s, docs/kernel.md
# The disk), so a program cannot read or write the disk under the file
# server's permissions, however it finds the server: a plain call, or
# DK_OPEN from another process, is E_PERM. A descriptor call cannot be
# forged (SYS_CALL refuses IO_ operations), which is what makes this the
# kernel's check rather than a convention.
#
# A disk call is a descriptor call (SYS_IOCALL) with IO_READ or IO_WRITE,
# the block as x and the centre of a page-sized buffer as y
# (include/layout.s), which reach the server as a1 to a4: the operation,
# the handle, the block and the buffer. The
# disk moves one block at a time, through the server's block window 0:
# a write copies the caller's buffer in, then gives the disk the command;
# a read gives the command, then copies the block out. The server arms
# the disk's interrupt after each command and goes back to receive, so it
# takes calls while the disk works; each waits in dk_ops, one per process
# (a process has one call at a time), and the next is started, in process
# order after the last, when the one in flight is done. dk_queued counts
# the calls waiting there, so that with none the server does not look
# through all NPROC entries for one.
#
# The disk is told once where its list is: one word, dk_list, the
# physical page of window 0. Every command moves one block (COUNT, 1 at
# reset), so only BLOCK and COMMAND change.
#
# Not a program on its own: a build includes it in a program's section.
# Its labels all start with dk_, since it shares the build's symbols.

        .compress
        .gp   USER_GP

        .equ  DK_REGS, V_DEVICE + PAGE * (SRC_DISK - 1)   # the disk's registers
        .equ  DK_IDLE, -1              # dk_cur with no command in flight

dk_main:
        li    a0, SYS_NAME             # for ps: a program of the image
        la    a1, dk_myname            # has no argv[0] to name it
        sys
        li    a0, SYS_DRIVE
        li    a1, SRC_DISK
        sys
        bltz  a0, dk_quit
        li    a0, SYS_WINDOW           # where blocks land
        li    a1, 0
        sys
        bltz  a0, dk_quit
        li    a0, SYS_GETPID           # the one process DK_OPEN serves:
        sys                            # the parent, read into the window
        mv    a1, a0                   # before any block is
        li    a0, SYS_PROC
        li    a2, V_BLOCK
        sys
        bnez  a0, dk_quit
        li    t0, V_BLOCK
        lw    t0, PI_PARENT(t0)
        sw    t0, dk_parent
        li    a0, SYS_PHYS
        li    a1, V_BLOCK
        sys
        bltz  a0, dk_quit
        li    t0, PAGE
        div   a0, a0, t0               # the window's centre: its page number
        sw    a0, dk_list
        li    a0, SYS_PHYS
        la    a1, dk_list
        sys
        bltz  a0, dk_quit
        li    t0, DK_REGS
        sw    a0, DISK_LIST(t0)
        li    a0, SYS_REGISTER
        la    a1, dk_name
        li    a2, DISK_PROTOCOL
        sys
        bgez  a0, dk_wait
dk_quit:                               # a0: why it cannot serve
        mv    a1, a0
        li    a0, SYS_EXIT
        sys

dk_wait:
        li    sp, USER_SP
        li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, dk_notice
        mv    s0, a0                   # s0: the caller
        bltz  a1, dk_io                # a descriptor call
        lw    t0, dk_parent            # a plain call: only the parent's
        bne   a5, t0, dk_perm          # DK_OPEN is served
        li    t0, DK_OPEN
        bne   a1, t0, dk_perm
        li    a0, SYS_GIVE
        mv    a1, s0
        li    a2, DISK_HANDLE
        sys
        mv    a5, a0
        j     dk_answer
dk_perm:
        li    a5, E_PERM
        j     dk_answer
dk_io:  li    a5, E_INVAL
        li    t0, IO_READ
        beq   a1, t0, 1f
        li    t0, IO_WRITE
        bne   a1, t0, dk_answer
1:      li    a5, E_BADF               # the server's one handle
        bnez  a2, dk_answer
        mv    a2, a3                   # a2: the block, a3: the buffer
        mv    a3, a4
        li    a5, E_NOBLOCK
        bltz  a2, dk_answer
        li    t0, DK_REGS
        lw    t0, DISK_BLOCKS(t0)
        bge   a2, t0, dk_answer        # past the end, or no disk at all
        shi   t1, s0, 1                # keep it until the disk is free
        la    t0, dk_ops               # (its IO_ operation is not 0)
        add   t0, t0, t1
        lw    t2, 0(t0)                # a call where there was none:
        bnez  t2, 2f                   # one more waits
        lw    t2, dk_queued
        addi  t2, t2, 1
        sw    t2, dk_queued
2:      sw    a1, 0(t0)
        la    t0, dk_blocks
        add   t0, t0, t1
        sw    a2, 0(t0)
        la    t0, dk_bufs
        add   t0, t0, t1
        sw    a3, 0(t0)
        lw    t0, dk_cur
        bgez  t0, dk_wait              # busy: it waits its turn
        lw    t0, dk_queued            # idle, and it is the only call
        li    t2, 1                    # waiting (the usual one, from
        bne   t0, t2, dk_next          # a lone client): start it now,
        mv    s2, t1                   # with no lap of dk_ops from
        la    t0, dk_ops               # dk_last to find it
        add   t0, t0, s2
        mv    t1, a1
        j     dk_start

# dk_answer: reply a5 to process s0, and go back to waiting.
dk_answer:
        li    a0, SYS_REPLY
        mv    a1, s0
        mv    a2, a5
        sys
        j     dk_wait

# Any other notice is not for the disk server: back to waiting. Taken
# for NOTE_ENDED, one naming a live process would drop its call, and
# the caller would wait for ever (docs/kernel.md, Messages for servers).
dk_notice:
        li    t0, NOTE_IRQ
        beq   a1, t0, dk_done
        li    t0, NOTE_ENDED
        bne   a1, t0, dk_wait
        shi   t0, a2, 1                # its waiting call failed with it
        la    t1, dk_ops
        add   t1, t1, t0
        lw    t0, 0(t1)
        beqz  t0, 1f                   # none waited (the one in flight
        sw    zero, 0(t1)              # is not in dk_ops): count stays
        lw    t0, dk_queued
        addi  t0, t0, -1
        sw    t0, dk_queued
1:      lw    t0, dk_cur
        bne   t0, a2, dk_wait
        li    t0, 1                    # the command in flight is nobody's
        sw    t0, dk_gone              # now, and the number may come back
        j     dk_wait

# dk_done: the command in flight has finished. Tell its caller how it
# went, copying a block it read out to it, then start the next.
dk_done:
        lw    s0, dk_cur
        bltz  s0, dk_wait              # nothing was asked of it
        li    t0, DK_REGS
        lw    t1, DISK_STATUS(t0)
        sw    zero, DISK_ACK(t0)
        li    t0, DK_IDLE
        sw    t0, dk_cur
        lw    t0, dk_gone
        bnez  t0, dk_next
        li    a5, E_IO
        li    t0, BLOCK_FAILED
        beq   t1, t0, 1f
        li    a5, 0
        lw    t0, dk_op
        li    t1, IO_READ
        bne   t0, t1, 1f
        li    a0, SYS_COPYOUT
        mv    a1, s0
        li    a2, V_BLOCK + BLOCK_T0
        lw    a3, dk_buf
        addi  a3, a3, BLOCK_T0
        li    a4, PAGE
        sys
        beqz  a0, 1f
        li    a5, E_FAULT
1:      li    a0, SYS_REPLY
        mv    a1, s0
        mv    a2, a5
        sys

# dk_next: start the next waiting call, after the last one started, if
# any is waiting.
dk_next:
        lw    t0, dk_queued
        beqz  t0, dk_wait              # none: nothing to look for
        lw    s0, dk_last
        li    s1, NPROC                # s1: how many are left to look at
1:      addi  s0, s0, 1
        li    t0, NPROC
        blt   s0, t0, 2f
        li    s0, 0
2:      shi   s2, s0, 1                # s2: its entries' offset
        la    t0, dk_ops
        add   t0, t0, s2
        lw    t1, 0(t0)
        bnez  t1, dk_start
        addi  s1, s1, -1
        bnez  s1, 1b
        j     dk_wait

# dk_start: give the disk process s0's call, its entry in dk_ops at t0,
# its op in t1 and its entries' offset in s2. A write first
# copies the caller's buffer in.
dk_start:
        sw    zero, 0(t0)
        lw    t0, dk_queued            # one fewer waits
        addi  t0, t0, -1
        sw    t0, dk_queued
        sw    s0, dk_last
        sw    t1, dk_op
        la    t0, dk_blocks
        add   t0, t0, s2
        lw    s3, 0(t0)                # s3: the block
        la    t0, dk_bufs
        add   t0, t0, s2
        lw    t0, 0(t0)
        sw    t0, dk_buf
        li    s4, BLOCK_READ           # s4: the command
        li    t2, IO_READ
        beq   t1, t2, 3f
        li    s4, BLOCK_WRITE
        li    a0, SYS_COPYIN
        mv    a1, s0
        addi  a2, t0, BLOCK_T0
        li    a3, V_BLOCK + BLOCK_T0
        li    a4, PAGE
        sys
        beqz  a0, 3f
        li    a0, SYS_REPLY            # nothing to write: try the next
        mv    a1, s0
        li    a2, E_FAULT
        sys
        j     dk_next
3:      sw    s0, dk_cur
        sw    zero, dk_gone
        li    t0, DK_REGS
        sw    s3, DISK_BLOCK(t0)
        sw    s4, DISK_COMMAND(t0)
        li    a0, SYS_ARM              # after the command: the interrupt
        li    a1, SRC_DISK             # is level-triggered, so one that
        sys                            # came first is not lost
        j     dk_wait

dk_cur: .word DK_IDLE                  # whose command is in flight
dk_gone: .word 0                       # 1 if that process has ended since
dk_op:  .word 0                        # ... its operation,
dk_buf: .word 0                        # and its buffer
dk_last: .word NPROC - 1               # whose call was started last
dk_queued: .word 0                     # how many calls wait in dk_ops
dk_list: .word 0                       # the disk's list: window 0's page
dk_parent: .word 0                     # the process DK_OPEN serves: init
dk_ops: .words NPROC                   # each process's waiting call: its
dk_blocks: .words NPROC                # operation, IO_READ or IO_WRITE (0 for none), the
dk_bufs: .words NPROC                  # block, and the buffer
dk_name: .string "disk"
dk_myname: .string "diskd"
dk_end:
        .assert dk_end <= V_USER + 9842, "diskd's image outgrew its page: move a table to its heap"
        .nocompress
