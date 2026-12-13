# The network server: the network device's driver, as a process. It
# drives source SRC_NET (SYS_DRIVE), so the device's registers are mapped
# into it and its interrupts come to it as notices, and registers as
# "net", protocol NET_PROTOCOL, before it takes its first call.
#
# Who may call it: anyone may ask its address (NT_ADDRESS), but frames go
# only to a holder of its one descriptor, which NT_OPEN gives to its
# parent and to no other process. The parent is init, which lets only
# the IP server inherit it (include/layout.s, docs/kernel.md The
# network), so a program cannot send frames under the IP server's name or
# read its traffic, however it finds the server: any other plain call,
# and NT_OPEN from another process, is E_PERM. A descriptor call cannot be
# forged (SYS_CALL refuses IO_ operations), which is what makes this the
# kernel's check rather than a convention.
#
# Frames move by descriptor calls (SYS_IOCALL): IO_WRITE sends, IO_READ
# receives and IO_LISTEN listens (include/layout.s), which reach the
# server as a1 to a4: the operation, the handle, then the frame or buffer
# and its length. Frames pass through two
# block windows of the server's: window 0 holds the frame being sent and
# window 1 the receive buffer the device fills, each told to the device
# once, by physical address. Only the server's windows are ever given to
# the device, so a client that ends cannot have its freed page written.
#
# Sending: a send's call is held, one per process (nt_sends), and the
# next is started, in process order after the last, when the device is
# free: its frame is copied into window 0 and the device takes it at
# once, failing it there if it is no frame; otherwise the caller is
# answered when the device has finished sending.
#
# Receiving: window 1 is given to the device whenever it holds no frame
# for a reader, and the device keeps up to nine more while it is full. A
# receive's call is held, one per process (nt_recvs), until a frame is
# there; frames go to waiting readers in process order after the last.
# A frame that arrives while nobody reads waits in window 1 (nt_held).
#
# Listening: a network stack cannot wait in a receive and take calls at
# once, so it calls IO_LISTEN instead, and the server notifies it
# (SYS_NOTIFY) once for each frame that waits with nobody reading; its
# receive then takes the frame at once. One process listens at a time.
#
# The server arms the device's interrupt only while it waits on the
# device for somebody: a send in flight, or a reader or listener with no
# frame to give. An armed device keeps the machine on only while some
# process waits on something, so a listener alone does not.
#
# Not a program on its own: a build includes it in a program's section.
# Its labels all start with nt_, since it shares the build's symbols.

        .compress
        .gp   USER_GP

        .assert PAGE == 3 * 3 * 3 * 3 * 3 * 3 * 3 * 3 * 3, "nt_main multiplies by PAGE with shi by 9: it must be 3^9"
        .equ  NT_REGS, V_DEVICE + PAGE * (SRC_NET - 1)   # the device's registers
        .equ  NT_TXBUF, V_BLOCK + BLOCK_T0             # window 0's first tryte
        .equ  NT_RXBUF, V_BLOCK + PAGE + BLOCK_T0      # window 1's
        .equ  NT_IDLE, -1              # nt_txpid with no send in flight

nt_main:
        li    a0, SYS_NAME             # for ps: a program of the image
        la    a1, nt_myname            # has no argv[0] to name it
        sys
        li    a0, SYS_DRIVE
        li    a1, SRC_NET
        sys
        bltz  a0, nt_quit
        li    s1, 0                    # windows 0 and 1, told to the device
1:      li    a0, SYS_WINDOW
        mv    a1, s1
        sys
        bltz  a0, nt_quit
        li    a0, SYS_PHYS
        shi   a1, s1, 9
        li    t0, V_BLOCK
        add   a1, a1, t0
        sys
        bltz  a0, nt_quit
        addi  a0, a0, BLOCK_T0
        li    t0, NT_REGS
        bnez  s1, 2f
        sw    a0, NET_TX_ADDR(t0)
        li    s1, 1
        j     1b
2:      sw    a0, NET_RX_ADDR(t0)
        li    t1, FRAME_MAX
        sw    t1, NET_RX_SIZE(t0)
        li    t1, NET_RECEIVE
        sw    t1, NET_RX_COMMAND(t0)
        li    a0, SYS_GETPID           # the one process NT_OPEN serves:
        sys                            # the parent, read into window 0
        mv    a1, a0                   # before any frame is sent
        li    a0, SYS_PROC
        li    a2, V_BLOCK
        sys
        bnez  a0, nt_quit
        li    t0, V_BLOCK
        lw    t0, PI_PARENT(t0)
        sw    t0, nt_parent
        li    a0, SYS_REGISTER
        la    a1, nt_name
        li    a2, NET_PROTOCOL
        sys
        bgez  a0, nt_wait
nt_quit:                               # a0: why it cannot serve
        mv    a1, a0
        li    a0, SYS_EXIT
        sys

nt_wait:
        li    sp, USER_SP
        li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, nt_notice
        mv    s0, a0                   # s0: the caller
        bltz  a1, nt_io                # a descriptor call
        li    t0, NT_ADDRESS           # a plain call: the address is
        beq   a1, t0, nt_address       # anyone's, the descriptor only
        lw    t0, nt_parent            # the parent's
        bne   a5, t0, nt_perm
        li    t0, NT_OPEN
        bne   a1, t0, nt_perm
        li    a0, SYS_GIVE
        mv    a1, s0
        li    a2, NET_HANDLE
        sys
        mv    a5, a0
        j     nt_answer
nt_perm:
        li    a5, E_PERM
        j     nt_answer
nt_io:  li    a5, E_BADF               # the server's one handle
        bnez  a2, nt_answer
        mv    a2, a3                   # a2: the frame or buffer,
        mv    a3, a4                   # a3: its length
        li    t0, IO_LISTEN
        beq   a1, t0, nt_listen
        li    a5, E_INVAL
        li    t0, IO_WRITE
        beq   a1, t0, nt_send
        li    t0, IO_READ
        bne   a1, t0, nt_answer
        li    t0, FRAME_MAX            # receive: room for any frame, so
        blt   a3, t0, nt_answer        # that none is too long to give
        la    s1, nt_recvs
        j     nt_hold
nt_send:
        li    t0, FRAME_MIN
        blt   a3, t0, nt_answer
        li    t0, FRAME_MAX
        bgt   a3, t0, nt_answer
        la    s1, nt_sends
# nt_hold: keep process s0's call, buffer a2 and count a3, in its entries
# of the table at s1 (count plus 1, 0 for none) and the buffers after it,
# NPROC words on; then see what can move.
nt_hold:
        li    a5, E_IO                 # nothing moves without a link
        li    t0, NT_REGS
        lw    t0, NET_LINK(t0)
        blez  t0, nt_answer
        shi   t0, s0, 1
        add   t0, t0, s1
        addi  a3, a3, 1
        sw    a3, 0(t0)
        sw    a2, 3 * NPROC(t0)
        lw    t1, -3(s1)               # one more held: the count before
        addi  t1, t1, 1                # the table
        sw    t1, -3(s1)
        # The slots nt_find walks: from the lowest held (the word before
        # the count) to the highest (the word before that). The only one
        # held has them to itself; another widens them to take it in.
        # They never narrow while any is held: a slot in them that holds
        # nothing costs a look, never a call.
        li    t2, 1
        beq   t1, t2, 2f
        lw    t2, -6(s1)
        bge   s0, t2, 1f
        sw    s0, -6(s1)
1:      lw    t2, -9(s1)
        ble   s0, t2, nt_poll
        sw    s0, -9(s1)
        j     nt_poll
2:      sw    s0, -6(s1)
        sw    s0, -9(s1)
        j     nt_poll

nt_address:
        li    t0, NT_REGS
        li    a0, SYS_REPLY
        mv    a1, s0
        li    a2, 0
        lw    a3, NET_MAC_HI(t0)
        lw    a4, NET_MAC_LO(t0)
        sys
        j     nt_wait

nt_listen:
        sw    s0, nt_listener
        sw    zero, nt_told            # a frame waiting is news to it
        li    a0, SYS_REPLY
        mv    a1, s0
        li    a2, 0
        sys
        j     nt_poll

# nt_answer: reply a5 to process s0, and go back to waiting.
nt_answer:
        li    a0, SYS_REPLY
        mv    a1, s0
        mv    a2, a5
        sys
        j     nt_wait

nt_notice:
        li    t0, NOTE_IRQ
        beq   a1, t0, nt_poll
        li    t0, NOTE_ENDED           # what it waited for goes with it
        bne   a1, t0, nt_wait
        shi   t0, a2, 1
        la    a0, nt_sends
        call  nt_drop
        la    a0, nt_recvs
        call  nt_drop
        lw    t0, nt_listener
        bne   t0, a2, 1f
        li    t0, NT_IDLE
        sw    t0, nt_listener
1:      lw    t0, nt_txpid
        bne   t0, a2, nt_wait
        li    t0, 1                    # the send in flight is nobody's now,
        sw    t0, nt_txgone            # and the number may come back
        j     nt_wait

# nt_poll: move everything the device lets move: finish a send, start
# the next, take a frame that has come, give it to a reader; then arm the
# interrupt if somebody still waits on the device, and wait for calls.
nt_poll:
        lw    s0, nt_txpid
        bltz  s0, nt_next
        li    t0, NT_REGS
        lw    t1, NET_TX_STATUS(t0)
        li    t2, NET_BUSY
        beq   t1, t2, nt_rx            # still sending
        sw    zero, NET_TX_ACK(t0)
        li    t0, NT_IDLE
        sw    t0, nt_txpid
        lw    t0, nt_txgone
        bnez  t0, nt_next
        call  nt_txreply

# nt_next: start the next waiting send, after the last one started, if
# any waits.
nt_next:
        la    a0, nt_sends
        lw    a1, nt_txlast
        call  nt_find
        bltz  s0, nt_rx
        sw    s0, nt_txlast
        lw    s2, 0(t0)
        addi  s2, s2, -1               # s2: its length
        lw    a2, 3 * NPROC(t0)
        sw    zero, 0(t0)
        lw    t1, nt_nsends
        addi  t1, t1, -1
        sw    t1, nt_nsends
        li    a0, SYS_COPYIN
        mv    a1, s0
        li    a3, NT_TXBUF
        mv    a4, s2
        sys
        li    a5, E_FAULT
        bnez  a0, 1f
        li    t0, NT_REGS
        sw    s2, NET_TX_LEN(t0)
        li    t1, NET_SEND
        sw    t1, NET_TX_COMMAND(t0)
        lw    t1, NET_TX_STATUS(t0)
        li    t2, NET_BUSY
        bne   t1, t2, 2f               # refused at once
        sw    s0, nt_txpid
        sw    zero, nt_txgone
        j     nt_rx
2:      sw    zero, NET_TX_ACK(t0)
        call  nt_txreply
        j     nt_next
1:      li    a0, SYS_REPLY
        mv    a1, s0
        mv    a2, a5
        sys
        j     nt_next

# nt_rx: take a frame the device has put in window 1, and give a held
# one to the next waiting reader. Window 1 goes back to the device only
# once the reader has the frame: copied out and answered. A copy that
# fails answers E_FAULT, and a reply that fails (the reader has ended)
# finds nobody; either way the frame stays for the next reader, and is
# news to the listener again.
nt_rx:
        lw    t0, nt_held
        bnez  t0, 1f
        li    t0, NT_REGS
        lw    t1, NET_RX_STATUS(t0)
        li    t2, NET_BUSY
        beq   t1, t2, nt_arm           # nothing yet
        sw    zero, NET_RX_ACK(t0)
        li    t2, NET_FAILED
        beq   t1, t2, 3f               # cannot happen: window 1 is RAM
        li    t1, 1
        sw    t1, nt_held
1:      la    a0, nt_recvs
        lw    a1, nt_rxlast
        call  nt_find
        bltz  s0, nt_tell              # nobody reads: it waits
        sw    s0, nt_rxlast
        lw    a3, 3 * NPROC(t0)        # its buffer
        sw    zero, 0(t0)
        lw    t1, nt_nrecvs
        addi  t1, t1, -1
        sw    t1, nt_nrecvs
        li    t0, NT_REGS
        lw    s3, NET_RX_LEN(t0)       # s3: the frame's length, which
        li    a0, SYS_COPYOUT          # fits: receive asks FRAME_MAX
        mv    a1, s0
        li    a2, NT_RXBUF
        mv    a4, s3
        sys
        bnez  a0, 2f
        li    a0, SYS_REPLY
        mv    a1, s0
        mv    a2, s3
        sys
        beqz  a0, 3f                   # given
        j     4f
2:      li    a0, SYS_REPLY
        mv    a1, s0
        li    a2, E_FAULT
        sys
4:      sw    zero, nt_told            # kept: tell the listener again
        j     nt_rx
3:      sw    zero, nt_held            # window 1 to the device again
        sw    zero, nt_told
        li    t0, NT_REGS
        li    t1, NET_RECEIVE
        sw    t1, NET_RX_COMMAND(t0)
        j     nt_rx

# nt_tell: a frame waits with nobody reading: tell the listener, once.
nt_tell:
        lw    a1, nt_listener
        bltz  a1, nt_arm
        lw    t0, nt_told
        bnez  t0, nt_arm
        li    t0, 1
        sw    t0, nt_told
        li    a0, SYS_NOTIFY
        sys

# nt_arm: let the device interrupt if somebody waits on it: a send in
# flight, or a reader or listener with no frame to give it. The
# interrupt is level-triggered, so one that came first is not lost.
nt_arm:
        lw    t0, nt_txpid
        bgez  t0, 1f
        lw    t0, nt_held
        bnez  t0, nt_wait
        lw    t0, nt_listener
        bgez  t0, 1f
        la    a0, nt_recvs
        li    a1, 0
        call  nt_find
        bltz  s0, nt_wait
1:      li    a0, SYS_ARM
        li    a1, SRC_NET
        sys
        j     nt_wait

# nt_txreply: answer process s0's send as the device says it went.
nt_txreply:
        li    t0, NT_REGS
        lw    t1, NET_TX_STATUS(t0)
        li    a2, 0
        li    t2, NET_FAILED
        bne   t1, t2, 1f
        li    a2, E_IO
1:      li    a0, SYS_REPLY
        mv    a1, s0
        sys
        ret

# nt_find: s0 = the first process after a1, in turn, with a call in the
# table at a0, and t0 its entry; s0 = NT_IDLE if none has. Only the
# slots nt_hold keeps every held call in are looked at, in the order a
# lap of the whole table from a1 would take them (none outside them
# holds anything), so it finds what the lap would. Clobbers t1..t3.
nt_find:
        li    s0, NT_IDLE
        lw    t2, -3(a0)               # none held: no need to look
        beqz  t2, 3f
        lw    t3, -9(a0)               # t3: the highest slot that may hold
        lw    t1, -6(a0)               # t1: the lowest
        sub   t2, t3, t1
        addi  t2, t2, 1                # t2: how many are left to look at
        mv    s0, a1
1:      addi  s0, s0, 1
        bgt   s0, t3, 4f               # past the highest, or below the
        bge   s0, t1, 2f               # lowest: on from the lowest
4:      mv    s0, t1
2:      shi   t0, s0, 1
        add   t0, t0, a0
        lw    t0, 0(t0)
        bnez  t0, 5f
        addi  t2, t2, -1
        bnez  t2, 1b
        li    s0, NT_IDLE
3:      ret
5:      shi   t0, s0, 1                # t0: its entry
        add   t0, t0, a0
        ret

# nt_drop: process t0 / 3 no longer has a call held in the table at a0,
# if it had one. Clobbers t1, t2.
nt_drop:
        add   t1, a0, t0
        lw    t2, 0(t1)
        beqz  t2, 1f
        sw    zero, 0(t1)
        lw    t2, -3(a0)
        addi  t2, t2, -1
        sw    t2, -3(a0)
1:      ret

nt_txpid: .word NT_IDLE                # whose send is in flight
nt_txgone: .word 0                     # 1 if that process has ended since
nt_txlast: .word NPROC - 1             # whose send was started last
nt_rxlast: .word NPROC - 1             # who was given a frame last
nt_held: .word 0                       # 1 while window 1 holds a frame
nt_listener: .word NT_IDLE             # who listens, NT_IDLE for nobody
nt_parent: .word 0                     # the process NT_OPEN serves: init
nt_told: .word 0                       # 1 once the listener knows of it
nt_shi: .word 0                        # the highest and lowest slot a held
nt_slo: .word 0                        # send may be in (nt_hold, nt_find),
nt_nsends: .word 0                     # how many sends are held, and
nt_sends: .words NPROC                 # each process's waiting send: its
nt_sbufs: .words NPROC                 # length plus 1 (0 for none), and frame
nt_rhi: .word 0                        # the same for receives: their slots,
nt_rlo: .word 0
nt_nrecvs: .word 0                     # how many,
nt_recvs: .words NPROC                 # each process's waiting receive: its
nt_rbufs: .words NPROC                 # size plus 1 (0 for none), and buffer
        .assert nt_sends - nt_nsends == 3, "nt_find finds the count before the table"
        .assert nt_nsends - nt_slo == 3, "and the lowest slot before that"
        .assert nt_slo - nt_shi == 3, "and the highest before that"
        .assert nt_recvs - nt_nrecvs == 3, "the same for receives"
        .assert nt_nrecvs - nt_rlo == 3, "the same for receives"
        .assert nt_rlo - nt_rhi == 3, "the same for receives"
nt_name: .string "net"
nt_myname: .string "netd"
nt_end:
        .assert nt_end <= V_USER + 9842, "netd's image outgrew its page: move a table to its heap"
        .nocompress
