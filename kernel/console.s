# Kernel console output, which is also the kernel's log: every code point
# the kernel prints is kept in a page of its own (log_base), the last
# LOG_SIZE of them, for SYS_LOG (info.tst) to read back, as Unix's dmesg
# reads the kernel's message buffer. Each helper clobbers only a0, a1
# and t0..t5, kflush and kdrain a2 too, as their comments say.
#
# Each hart gathers what it prints in a line of its own (con_buf, a word
# a code point), and puts
# the line on the console and in the log under C when it ends: at a
# newline, when CON_LINE code points fill it, and where the kernel is about to
# leave this hart's pass through it (kflush: resume, idle, hart_leave). So
# no line of one hart lands inside another's, whatever the other locks,
# and C is held for a line, not across whatever composes it.

        .assert PAGE == 3 * 3 * 3 * 3 * 3 * 3 * 3 * 3 * 3, "log_init multiplies by PAGE with shi by 9: it must be 3^9"
        .assert CON_LINE == 3 * 3 * 3 * 3 * 3, "kout multiplies by CON_LINE with shi by 5: it must be 3^5"
        .compress
# kout: print code point t0, into this hart's line. Clobbers t2, t3, t5,
# and keeps the rest while it flushes, in con_save: callers hold their
# place in t1, t4, a0 or a1, and a panic may come with no stack.
kout:
        addi  t5, tp, HART_MAX
        shi   t2, t5, 1
        la    t3, con_n
        add   t3, t3, t2               # t3: its count
        lw    t2, 0(t3)
        addi  t2, t2, 1
        sw    t2, 0(t3)
        shi   t5, t5, 5                # its line, CON_LINE words a hart:
        add   t5, t5, t2               # word count - 1 of it
        shi   t5, t5, 1
        la    t3, con_buf - 3
        add   t5, t5, t3
        sw    t0, 0(t5)
        li    t3, '\n'
        beq   t0, t3, 1f
        li    t3, CON_LINE
        blt   t2, t3, 2f
1:      addi  t5, tp, HART_MAX
        shi   t5, t5, 3                # 9 words a hart
        la    t3, con_save
        add   t3, t3, t5
        sw    t0, 0(t3)
        sw    t1, 3(t3)
        sw    t4, 6(t3)
        sw    a0, 9(t3)
        sw    a1, 12(t3)
        sw    a2, 15(t3)
        sw    ra, 18(t3)
        call  kflush
        addi  t5, tp, HART_MAX
        shi   t5, t5, 3
        la    t3, con_save
        add   t3, t3, t5
        lw    t0, 0(t3)
        lw    t1, 3(t3)
        lw    t4, 6(t3)
        lw    a0, 9(t3)
        lw    a1, 12(t3)
        lw    a2, 15(t3)
        lw    ra, 18(t3)
2:      ret

# kflush: put this hart's line, if any, on the console and in the log,
# under C. Clobbers a2, t0..t5.
kflush:
        addi  t0, tp, HART_MAX
        shi   t0, t0, 1
        la    t1, con_n
        add   t0, t0, t1
        lw    t0, 0(t0)
        beqz  t0, 1f
        mv    t5, ra
        la    t0, con_lk
        li    t1, LOCK_C
        call  ltake
        call  kdrain
        la    t0, con_lk
        li    t1, LOCK_C
        call  lgive
        mv    ra, t5
1:      ret

# kdrain: put this hart's line on the console and in the log, once boot
# has given the log its page, and empty it. Under C. Clobbers a2, t0..t4.
kdrain:
        addi  t4, tp, HART_MAX
        shi   t3, t4, 1
        la    t2, con_n
        add   t2, t2, t3
        lw    t1, 0(t2)
        sw    zero, 0(t2)
        shi   t4, t4, 6                # CON_LINE words a hart
        la    t3, con_buf
        add   t4, t4, t3               # t4: its first word
        shi   t1, t1, 1
        add   t1, t1, t4               # t1: just past its last
1:      bge   t4, t1, 3f
        lw    t0, 0(t4)
        li    t2, V_CONSOLE
        sw    t0, 0(t2)
        lw    t2, log_base
        beqz  t2, 2f
        lw    t3, log_pos
        addi  a2, t3, 1
        sw    a2, log_pos
        li    a2, LOG_SIZE
        rem   t3, t3, a2               # log_pos is never negative
        add   t2, t2, t3
        st    t0, 0(t2)                # the log keeps a tryte, as it did
2:      addi  t4, t4, 3
        j     1b
3:      ret

# kputs_raw: this hart's line, then the 0-terminated string at a0, straight
# to the console with no lock and not in the log, for a panic, which may
# come while the hart holds C. Clobbers a0, t0..t3.
kputs_raw:
        addi  t0, tp, HART_MAX
        shi   t1, t0, 1
        la    t2, con_n
        add   t2, t2, t1
        lw    t1, 0(t2)
        sw    zero, 0(t2)
        shi   t0, t0, 6
        la    t2, con_buf
        add   t0, t0, t2
        shi   t1, t1, 1
        add   t1, t1, t0
        li    t2, V_CONSOLE
1:      bge   t0, t1, 2f
        lw    t3, 0(t0)
        sw    t3, 0(t2)
        addi  t0, t0, 3
        j     1b
2:      lt    t0, 0(a0)
        beqz  t0, 3f
        sw    t0, 0(t2)
        addi  a0, a0, 1
        j     2b
3:      ret

# kconout: put the a1 (> 0) trytes at a0 on the console, and not in the
# log: a driver's output (console.tst, conout), under C. This hart's line
# is empty here: each pass ends with a flush, and conout prints nothing
# of its own first; a build with checks panics if it is not, as the line
# would come out after the chunk. Four steps a tryte, as the server's own
# loop took. Clobbers a0, a1, t0..t5.
kconout:
        li    t0, KCHECKS
        beqz  t0, 1f
        addi  t0, tp, HART_MAX
        shi   t0, t0, 1
        la    t1, con_n
        add   t0, t0, t1
        lw    t0, 0(t0)
        bnez  t0, con_not_empty
1:      mv    t5, ra
        la    t0, con_lk
        li    t1, LOCK_C
        call  ltake
        li    t0, V_CONSOLE
        add   a1, a1, a0               # a1: just past the last
1:      lt    t1, 0(a0)
        sw    t1, 0(t0)
        addi  a0, a0, 1
        blt   a0, a1, 1b
        la    t0, con_lk
        li    t1, LOCK_C
        call  lgive
        mv    ra, t5
        ret

# kputc: print code point a0.
kputc:
        mv    t0, a0
        j     kout                     # which returns to our caller

# kputs: print the 0-terminated string at a0.
kputs:
        mv    t4, ra
1:      lt    t0, 0(a0)
        beqz  t0, 2f
        call  kout
        addi  a0, a0, 1
        j     1b
2:      jalr  zero, 0(t4)

# kputs_upto: print the string at a0, at most a1 (> 0) trytes of it, as
# kputs does; a0 = 1 if it ended with its 0, else 0 (console.tst).
kputs_upto:
        mv    t4, ra
        add   a1, a1, a0               # a1: just past the last
1:      lt    t0, 0(a0)
        beqz  t0, 2f
        call  kout
        addi  a0, a0, 1
        blt   a0, a1, 1b
        li    a0, 0
        jalr  zero, 0(t4)
2:      li    a0, 1
        jalr  zero, 0(t4)

# kputn: print a0 in decimal.
kputn:
        addi  sp, sp, -21              # ra, and 18 trytes for the digits above
        sw    ra, 0(sp)                # it on this hart's stack: a word is
                                       # centred on its address, so the frame
                                       # is sp - 1 to sp + 19, the digits
                                       # sp + 2 up to it
        mv    t3, a0
        bgez  t3, 1f
        li    t0, '-'
        call  kout
        neg   t3, a0
1:      addi  t4, sp, 20
        li    t1, 10
2:      rem   t2, t3, t1
        addi  t2, t2, '0'
        addi  t4, t4, -1
        st    t2, 0(t4)
        div   t3, t3, t1
        bnez  t3, 2b
        addi  t1, sp, 20
3:      lt    t0, 0(t4)
        call  kout
        addi  t4, t4, 1
        bne   t4, t1, 3b
        lw    ra, 0(sp)
        addi  sp, sp, 21
        ret

# log_init: give the log its page. Hart 0 calls it at boot, after
# page_init and before the boot report, so the report is in the log.
# Clobbers a0, t0..t5.
log_init:
        addi  sp, sp, -3
        sw    ra, 0(sp)
        call  k$take_page              # not cleared: log reads only what
                                       # was printed
        shi   t0, a0, 9
        li    t1, DMAP - 9841          # the page's first tryte
        add   t0, t0, t1
        sw    t0, log_base
        lw    ra, 0(sp)
        addi  sp, sp, 3
        ret
        .nocompress
