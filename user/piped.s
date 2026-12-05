# The pipe server: pipes, as a process. It registers as "pipe", protocol
# PIPE_PROTOCOL, before it takes its first call; clients find it by that
# name (SYS_LOOKUP).
#
# PP_PIPE gives the caller two descriptors (SYS_RESERVE, then SYS_FILL
# once both are reserved): a pipe's read end and its write end. What is
# written on one is read from the other, in order, through a buffer of
# PP_SIZE trytes here. Both ends are handles of this server, pipe k's
# read end 2k and its write end 2k + 1, and reach it as descriptor calls,
# IO_READ and IO_WRITE, from whoever holds a copy: the shell starts each
# program of a pipeline with one end as its standard input or output.
#
# A read waits while the pipe is empty and a write end is still open,
# then gives what there is, up to n; once every write end has closed it
# gives 0, the end. A read whose copy to the caller fails is E_FAULT and
# takes nothing: what it would have had stays for the next read, as it
# does for a reader killed before the answer reaches it. A write
# waits until all n trytes have gone into the buffer, so a writer sees a
# partial count only when it cannot finish after some went in, which a
# reader may have had already: a copy from its buffer fails (E_FAULT if
# none of it went in), or every read end closes (E_PIPE if none went
# in: nobody would read it). The writer is sent SIGPIPE then, as Unix
# sends it, which ends it unless it ignores or catches the signal; its
# next write is E_PIPE. The kernel says
# when the last descriptor for an end goes (NOTE_CLOSED); a pipe whose
# two ends are gone is free again. A caught signal to a caller whose call
# is held (NOTE_INTR) ends the call as it stands: a read with E_INTR,
# having taken nothing, a write with how much went in, or E_INTR if none.
#
# A waiting call is held, unanswered, one per process (pp_kinds), as the
# console server holds a reader. After each held call, and each end
# closing that leaves the other open, the server moves what it can for every held call, in process
# order, again until nothing moves; it walks only the slots from the
# lowest held call to the highest (pp_lo, pp_hi), so a few held calls
# cost a few slots, not all NPROC.
#
# Not a program on its own: a build includes it in a program's section.
# Its labels all start with pp_, since it shares the build's symbols.

        .compress
        .gp   USER_GP

        .equ  PP_NPIPE, NHANDLE / 2    # pipes, two handles each
        .equ  PP_SIZE, 729             # trytes a pipe holds
        .equ  PP_CHUNK, 243            # trytes moved at a time
        .equ  PP_READER, 1             # pp_kinds: a held read,
        .equ  PP_WRITER, 2             # or a held write

pp_main:
        li    a0, SYS_BRK              # the pipes' buffers are its heap
        li    a1, BRK_QUERY
        sys
        la    t0, pp_ring
        sw    a0, 0(t0)
        li    t0, PP_NPIPE * PP_SIZE
        add   a1, a0, t0
        li    a0, SYS_BRK
        sys
        bltz  a0, pp_fail
        li    a0, SYS_NAME             # for ps: a program of the image
        la    a1, pp_myname            # has no argv[0] to name it
        sys
        li    a0, SYS_REGISTER
        la    a1, pp_name
        li    a2, PIPE_PROTOCOL
        sys
        bgez  a0, pp_wait
pp_fail:
        mv    a1, a0                   # why it cannot serve
        li    a0, SYS_EXIT
        sys

pp_wait:
        li    a0, SYS_RECEIVE
        sys
        li    t0, FROM_KERNEL
        beq   a0, t0, pp_notice
        mv    s0, a0                   # s0: the caller
        li    t0, PP_PIPE
        beq   a1, t0, pp_pipe
        li    t0, IO_READ
        beq   a1, t0, pp_read
        li    t0, IO_WRITE
        beq   a1, t0, pp_write
pp_inval:
        li    a2, E_INVAL

# pp_answer: reply a2 to process s0, and go back to waiting.
pp_answer:
        li    a0, SYS_REPLY
        mv    a1, s0
        sys
        j     pp_wait

# pipe(): a free pipe, its read end and then its write end given to the
# caller: a0 = the read end's descriptor, a1 the write end's. Both are
# reserved before the pipe is taken and filled last (SYS_RESERVE,
# SYS_FILL), so E_MFILE gives nothing and takes no pipe.
pp_pipe:
        li    s1, 0                    # s1: the pipe
1:      li    t0, 3
        mul   s2, s1, t0               # s2: its entries' offset
        la    t0, pp_used
        add   t0, t0, s2
        lw    t1, 0(t0)
        beqz  t1, 2f
        addi  s1, s1, 1
        li    t0, PP_NPIPE
        blt   s1, t0, 1b
        li    a2, E_NOSPC
        j     pp_answer
2:      li    a0, SYS_RESERVE          # both descriptors before anything
        mv    a1, s0                   # changes: E_MFILE leaves the caller's
        sys                            # table and the pipe as they were,
        mv    a2, a0                   # the reply freeing what was reserved
        bltz  a0, pp_answer
        mv    s3, a0                   # s3: the read end's descriptor
        li    a0, SYS_RESERVE
        mv    a1, s0
        sys
        mv    a2, a0
        bltz  a0, pp_answer
        mv    s4, a0                   # s4: the write end's
        la    t0, pp_used
        add   t0, t0, s2
        li    t1, 1
        sw    t1, 0(t0)
        la    t0, pp_heads
        add   t0, t0, s2
        sw    zero, 0(t0)
        la    t0, pp_counts
        add   t0, t0, s2
        sw    zero, 0(t0)
        la    t0, pp_rgone
        add   t0, t0, s2
        sw    zero, 0(t0)
        la    t0, pp_wgone
        add   t0, t0, s2
        sw    zero, 0(t0)
        li    a0, SYS_FILL             # a fill fails only once the caller's
        mv    a1, s0                   # process has ended (E_NOPROC)
        mv    a2, s3
        add   a3, s1, s1               # the read end
        sys
        bgez  a0, 3f
        la    t0, pp_used              # nobody has either end: the pipe
        add   t0, t0, s2               # was never seen
        sw    zero, 0(t0)
        mv    a2, a0
        j     pp_answer
3:      li    a0, SYS_FILL
        mv    a1, s0
        mv    a2, s4
        add   a3, s1, s1
        addi  a3, a3, 1                # the write end
        sys
        bgez  a0, 4f
        la    t0, pp_wgone             # nobody will write: the pipe goes
        add   t0, t0, s2               # once the read end closes with the
        li    t1, 1                    # caller's process
        sw    t1, 0(t0)
        mv    a2, a0
        j     pp_answer
4:      mv    a2, s3
        mv    a3, s4
        li    a0, SYS_REPLY
        mv    a1, s0
        sys
        j     pp_wait

# A descriptor's read(handle, buffer, n), on a read end: hold it.
pp_read:
        li    t0, 2
        rem   t1, a2, t0
        bnez  t1, pp_badf              # a write end
        li    s4, PP_READER
        j     1f
# A descriptor's write(handle, buffer, n), on a write end: hold it, or
# E_PIPE at once if nobody can read it.
pp_write:
        li    t0, 2
        rem   t1, a2, t0
        beqz  t1, pp_badf              # a read end
        li    s4, PP_WRITER
1:      bltz  a4, pp_inval
        bnez  a4, 2f
        li    a2, 0                    # nothing asked: nothing to wait for
        j     pp_answer
2:      li    t0, 2
        div   s1, a2, t0               # s1: the pipe
        li    t0, 3
        mul   t0, s0, t0               # t0: the caller's entries' offset
        la    t1, pp_pipes
        add   t1, t1, t0
        sw    s1, 0(t1)
        la    t1, pp_bufs
        add   t1, t1, t0
        sw    a3, 0(t1)
        la    t1, pp_ns
        add   t1, t1, t0
        sw    a4, 0(t1)
        la    t1, pp_dones
        add   t1, t1, t0
        sw    zero, 0(t1)
        la    t1, pp_kinds
        add   t1, t1, t0
        sw    s4, 0(t1)
        lw    t0, pp_lo                # the only place a call is held,
        min   t0, t0, t1               # so the only place pp_serve's
        sw    t0, pp_lo                # bounds have to take one in
        lw    t0, pp_hi
        max   t0, t0, t1
        sw    t0, pp_hi
        j     pp_serve
pp_badf:
        li    a2, E_BADF
        j     pp_answer

# An end of a pipe has no descriptor left: a pipe with neither is free.
# A process ended: drop the call it had held. A caller whose call is held
# has a caught signal waiting: answer it as it stands (pp_intr).
pp_notice:
        li    t0, NOTE_CLOSED
        bne   a1, t0, 3f
        li    t0, 2
        div   s1, a2, t0               # s1: the pipe
        rem   t1, a2, t0               # t1: 0 the read end, 1 the write end
        li    t0, 3
        mul   s2, s1, t0
        la    t0, pp_rgone
        beqz  t1, 1f
        la    t0, pp_wgone
1:      add   t0, t0, s2
        li    t1, 1
        sw    t1, 0(t0)
        la    t0, pp_rgone
        add   t0, t0, s2
        lw    t1, 0(t0)
        la    t0, pp_wgone
        add   t0, t0, s2
        lw    t2, 0(t0)
        add   t1, t1, t2
        li    t0, 2
        blt   t1, t0, pp_serve         # one is left: held calls may finish
        la    t0, pp_used
        add   t0, t0, s2
        sw    zero, 0(t0)
        j     pp_wait
3:      li    t0, NOTE_INTR
        beq   a1, t0, pp_intr
        li    t0, NOTE_ENDED
        bne   a1, t0, pp_wait
        li    t0, 3
        mul   t0, a2, t0
        la    t1, pp_kinds
        add   t1, t1, t0
        sw    zero, 0(t1)
        j     pp_wait

# NOTE_INTR: caller a2, whose call is held, has a caught signal waiting.
# A held read has taken nothing, since a read is held only while its pipe
# has nothing for it: E_INTR, and what comes later is the next read's. A
# held write says how much of it went in, which a reader may have had
# already, or E_INTR if none did; the rest is the writer's to send again.
# Either way the call is no longer held, so no pass moves anything for
# it. A caller holding nothing here any more (answered since) is left
# alone; the kernel names only a caller still held, so that is a guard.
pp_intr:
        mv    s0, a2                   # s0: the caller
        li    t0, 3
        mul   t1, a2, t0               # t1: its entries' offset
        la    t0, pp_kinds
        add   t0, t0, t1
        lw    t2, 0(t0)                # t2: its kind of call
        beqz  t2, pp_wait
        sw    zero, 0(t0)
        li    a2, E_INTR
        li    t0, PP_WRITER
        bne   t2, t0, pp_answer
        la    t0, pp_dones
        add   t0, t0, t1
        lw    t0, 0(t0)
        beqz  t0, pp_answer
        mv    a2, t0
        j     pp_answer

# pp_serve: for each process with a held call, in process order, move
# what can be moved, answering each call that is done; then again, while
# anything moved. Then go back to waiting.
#
# The walk runs after every held call and most notices, and nearly every
# slot holds nothing, so it covers only pp_lo to pp_hi, which hold every
# held call: a hold widens them, and each pass sets them to the calls it
# leaves held, since nothing is held during a pass and it visits them
# all. Bounds too wide cost steps; too narrow, a call nobody answers, so
# nothing else narrows them (an ended process's call is cleared, and
# left inside them). In them it steps a pointer through pp_kinds, four
# instructions a slot, and works out the process and its offset only for
# a held call. t5 and t6 last the whole pass: a held call's code uses t0
# to t4, as pp_put does, and a system call answers in the a registers.
pp_serve:
        li    s5, 0                    # s5: 1 once something moved
        lw    t5, pp_lo                # t5: the process's pp_kinds entry
        lw    t6, pp_hi
        addi  t6, t6, 3                # t6: past the last that may hold one
        la    t0, pp_kinds + NPROC * 3 # none left held yet (8f)
        sw    t0, pp_lo
        la    t0, pp_kinds - 3
        sw    t0, pp_hi
        ble   t6, t5, pp_wait          # nothing held
1:      lw    s4, 0(t5)                # s4: its kind of call
        bnez  s4, 2f
3:      addi  t5, t5, 3
        blt   t5, t6, 1b
        bnez  s5, pp_serve
        j     pp_wait
# A held call's code ends here, answered or not. One still held bounds
# the next pass: the walk goes up, so it is the highest yet.
8:      lw    t0, 0(t5)
        beqz  t0, 3b
        sw    t5, pp_hi
        lw    t0, pp_lo
        min   t0, t0, t5
        sw    t0, pp_lo
        j     3b
2:      la    t0, pp_kinds
        sub   s7, t5, t0               # s7: its entries' offset
        li    t0, 3
        div   s6, s7, t0               # s6: the process
        la    t0, pp_pipes
        add   t0, t0, s7
        lw    s1, 0(t0)                # s1: the pipe
        li    t0, 3
        mul   s2, s1, t0               # s2: the pipe's entries' offset
        la    t0, pp_counts
        add   t0, t0, s2
        lw    s3, 0(t0)                # s3: what it holds
        li    t0, PP_WRITER
        beq   s4, t0, 5f

        bnez  s3, 2f                   # a read: something to give,
        la    t0, pp_wgone             # or the end, or nothing yet
        add   t0, t0, s2
        lw    t0, 0(t0)
        beqz  t0, 8b
        li    a2, 0
        j     7f
2:      la    t0, pp_ns
        add   t0, t0, s7
        lw    s8, 0(t0)                # s8: how much: n,
        ble   s8, s3, 3f
        mv    s8, s3                   # or what it holds,
3:      li    t0, PP_CHUNK
        ble   s8, t0, 4f
        mv    s8, t0                   # or a chunk
# Straight from the ring to the caller, then the answer, and only then
# out of the pipe: the answer reaching the caller is the point the read
# happens. A copy that fails (a buffer the caller does not have, or a
# caller killed since it was held) takes nothing, nor does an answer
# that finds the caller killed after its copy: the next read gets it.
# Nothing else touches the ring meanwhile, since the server is one
# thread. What it holds may run past the buffer's end and on from its
# start: two copies then.
4:      li    t0, PP_SIZE
        mul   t1, s1, t0
        lw    t0, pp_ring
        add   t1, t1, t0               # t1: the pipe's buffer
        la    t0, pp_heads
        add   t0, t0, s2
        lw    t2, 0(t0)                # t2: where what it holds starts
        li    t3, PP_SIZE
        sub   t3, t3, t2               # t3: the first copy: to the
        ble   t3, s8, 9f               # buffer's end,
        mv    t3, s8                   # or all of it
9:      la    t0, pp_bufs
        add   t0, t0, s7
        lw    t4, 0(t0)                # t4: the caller's buffer
        li    a0, SYS_COPYOUT
        mv    a1, s6
        add   a2, t1, t2
        mv    a3, t4
        mv    a4, t3
        sys
        li    s5, 1
        li    a2, E_FAULT
        bnez  a0, 7f
        sub   a4, s8, t3               # the rest, from the buffer's start
        beqz  a4, 9f
        li    a0, SYS_COPYOUT
        mv    a1, s6
        mv    a2, t1
        add   a3, t4, t3
        sys
        li    a2, E_FAULT
        bnez  a0, 7f
9:      sw    zero, 0(t5)              # copied: answer it with s8
        li    a0, SYS_REPLY
        mv    a1, s6
        mv    a2, s8
        sys
        bnez  a0, 8b                   # killed since: it stays in the pipe
        la    t0, pp_counts            # answered: now it is taken
        add   t0, t0, s2
        sub   t3, s3, s8
        sw    t3, 0(t0)
        add   t2, t2, s8
        li    t0, PP_SIZE
        blt   t2, t0, 9f
        sub   t2, t2, t0               # round the buffer
9:      la    t0, pp_heads
        add   t0, t0, s2
        sw    t2, 0(t0)
        j     8b

5:      la    t0, pp_rgone             # a write: nobody to read it,
        add   t0, t0, s2
        lw    t0, 0(t0)
        beqz  t0, 6f
        li    a0, SYS_KILL             # and SIGPIPE, which ends it unless
        mv    a1, s6                   # it ignores or catches it
        li    a2, KILL_ANY
        li    a3, SIGPIPE
        sys
# What of it went in has happened, and a reader may have had it before
# it went: the write says how much, as Linux's does, and the next write
# is E_PIPE. Only a write with none of it in is E_PIPE.
        la    t0, pp_dones
        add   t0, t0, s7
        lw    a2, 0(t0)
        bnez  a2, 7f
        li    a2, E_PIPE
        j     7f
6:      li    t0, PP_SIZE              # or room for some of the rest
        sub   t1, t0, s3               # t1: the room
        beqz  t1, 8b
        la    t0, pp_ns
        add   t0, t0, s7
        lw    s8, 0(t0)
        la    t0, pp_dones
        add   t0, t0, s7
        lw    t2, 0(t0)                # t2: written so far
        sub   s8, s8, t2               # s8: how much: the rest,
        ble   s8, t1, 9f
        mv    s8, t1                   # or the room,
9:      li    t0, PP_CHUNK
        ble   s8, t0, 9f
        mv    s8, t0                   # or a chunk
9:      li    a0, SYS_COPYIN
        mv    a1, s6
        la    t0, pp_bufs
        add   t0, t0, s7
        lw    a2, 0(t0)
        add   a2, a2, t2
        la    a3, pp_tmp
        mv    a4, s8
        sys
        li    s5, 1
        beqz  a0, 9f
# A copy in that fails changes nothing in the pipe, since it goes to
# pp_tmp first. If nothing of this write has gone in it failed, E_FAULT;
# if earlier chunks have, they may be read already, so it says how many.
        li    a2, E_FAULT
        beqz  t2, 7f
        mv    a2, t2
        j     7f
9:      call  pp_put                   # from pp_tmp
        la    t0, pp_dones
        add   t0, t0, s7
        lw    t1, 0(t0)
        add   t1, t1, s8
        sw    t1, 0(t0)
        la    t0, pp_ns
        add   t0, t0, s7
        lw    a2, 0(t0)
        bne   t1, a2, 8b               # not all of it yet

7:      sw    zero, 0(t5)              # answer it with a2
        li    a0, SYS_REPLY
        mv    a1, s6
        sys
        j     8b

# pp_put: move s8 trytes from pp_tmp into pipe s1, which has room, at
# the end of what it holds. s2 is the pipe's entries' offset. Clobber
# t0..t4, a0 and a5.
pp_put:
        li    t0, PP_SIZE
        mul   t1, s1, t0
        lw    t0, pp_ring
        add   t1, t1, t0               # t1: the pipe's buffer
        la    t0, pp_heads
        add   t0, t0, s2
        lw    t2, 0(t0)                # t2: where it starts
        la    t0, pp_counts
        add   t0, t0, s2
        lw    t3, 0(t0)                # t3: what it holds
        add   t2, t2, t3               # t2: where it ends
        li    t0, PP_SIZE
        blt   t2, t0, 1f
        sub   t2, t2, t0               # round the buffer
1:      sub   t4, t0, t2               # room up to the buffer's end:
        min   t4, t4, s8               # t4, what goes there
        sub   a0, s8, t4               # a0, the rest, from its start
        add   t0, t1, t2               # t0: there in the buffer
        la    a5, pp_tmp
        add   t2, a5, t4               # t2: the rest in pp_tmp (tmove
        tmove t0, a5, t4               # moves its registers: work it out
        tmove t1, t2, a0               # first); a count of 0 moves none
        la    t0, pp_counts            # it holds more
        add   t0, t0, s2
        add   t3, t3, s8
        sw    t3, 0(t0)
        ret

pp_used:  .words PP_NPIPE              # each pipe: 1 while in use,
pp_heads: .words PP_NPIPE              # where what it holds starts,
pp_counts: .words PP_NPIPE             # how much it holds,
pp_rgone: .words PP_NPIPE              # 1 once its read end has closed,
pp_wgone: .words PP_NPIPE              # 1 once its write end has
pp_kinds: .words NPROC                 # each process's held call: PP_READER,
                                       # PP_WRITER, or 0 for none;
pp_pipes: .words NPROC                 # on which pipe,
pp_bufs:  .words NPROC                 # its buffer,
pp_ns:    .words NPROC                 # its n,
pp_dones: .words NPROC                 # and, writing, how much has gone in
pp_lo:    .word pp_kinds + NPROC * 3   # pp_kinds entries from pp_lo to pp_hi
pp_hi:    .word pp_kinds - 3           # hold every held call (pp_serve);
                                       # past the end and before the start: none
pp_name:  .string "pipe"
pp_myname: .string "piped"
pp_tmp:   .zero PP_CHUNK               # what one copy in moves
pp_ring:  .word 0                     # where the pipes' buffers start,
                                       # PP_SIZE trytes each, in its heap
pp_end:
        .assert pp_end <= V_USER + 9842, "piped's image outgrew its page: move a table to its heap"
        .nocompress
