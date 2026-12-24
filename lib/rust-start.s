# Start code and runtime for a Rust program (detrytus docs/rust.md).
# tools/fs.py has `detrytus ll` translate the program with
# include/layout.s and this file included ahead of it.
#
# spawnw starts a process at V_USER with a0 = argc, a1 = argv, a block
# of words, and a2 = its environment block. Rust lays out an array of pointers 4 bytes (trytes) apiece,
# each byte 0..255, so the start code copies argv that way onto the
# stack and calls main(argc, argv). What main returns, an i32 held as
# its unsigned value, is the exit code.

        .equ  I32_MASK, 4294967295     # 2^32 - 1
        .equ  I32_SIGN, 2147483648     # 2^31

        .section program, V_USER, V_USER
        .gp   USER_GP                  # set by spawnw
_start: la    tp, rt$more              # the first thread's own words (syscall)
        la    t0, rt$argc              # its environment, for trystd's env
        sw    a2, 6(t0)
        mv    s1, a0
        mv    s2, a1
        li    t0, 4                    # room for argc pointers, in words
        mul   t1, a0, t0
        addi  t1, t1, 2
        li    t0, 3
        div   t1, t1, t0
        shi   t1, t1, 1                # back up to a multiple of 3
        sub   sp, sp, t1
        addi  s3, sp, -1               # the copy: its lowest tryte
        li    t2, 255
        li    t3, -8
        mv    t4, s3                   # where the next pointer goes
        mv    t5, s2                   # the next word of argv
        li    t6, 0
1:      bge   t6, s1, 3f
        lw    a2, 0(t5)
        li    a3, 4
2:      band  a4, a2, t2               # a pointer's bytes, low first
        st    a4, 0(t4)
        bsh   a2, a2, t3
        addi  t4, t4, 1
        addi  a3, a3, -1
        bnez  a3, 2b
        addi  t5, t5, 3
        addi  t6, t6, 1
        j     1b
3:      la    t0, rt$argc              # for trystd's env::args
        sw    s1, 0(t0)
        sw    s3, 3(t0)
        mv    a0, s1
        mv    a1, s3
        call  main
        li    t0, I32_SIGN             # the i32 as a signed value
        bxor  a0, a0, t0
        sub   a1, a0, t0
        li    a0, SYS_EXIT
        sys

# syscall, rt_words and abort (what a panic does): the system-call
# entry every Rust program makes its calls through, over six words at tp
# (#241).
        .include "rust-sys.s"

# on_stack(top, f, data): call f(data) on another stack, which starts
# below top (a word address), and come back to this one: for a thread
# whose half page of stack is too small (trystd::thread::with_stack).
on_stack:
        addi  sp, sp, -6
        sw    ra, 0(sp)
        sw    s1, 3(sp)
        mv    s1, sp                   # this stack, kept across the call
        mv    sp, a0
        mv    a0, a2
        jalr  ra, 0(a1)
        mv    sp, s1
        lw    ra, 0(sp)
        lw    s1, 3(sp)
        addi  sp, sp, 6
        ret

# signal_words(sig, frame, run): run(sig, frame), with tp at six words
# of its own just below sp. A caught signal's handler runs on them, so
# its calls leave the words of the call the signal cut short, which
# syscall makes again from them (#241). sigreturn gives tp back.
signal_words:
        addi  sp, sp, -18
        mv    tp, sp
        jalr  zero, 0(a2)

# sleep_ticks(n): wait n ticks of the time CSR. SYS_SLEEP takes the
# time to wake at in two words, which outgrow an i32 after 35 minutes,
# so the sum is made here (rt$later).
sleep_ticks:
        jal   t6, rt$later
1:      li    a0, SYS_SLEEP            # until then, a signal or not
        sys
        li    t0, E_INTR
        beq   a0, t0, 1b
        ret

# ticks(): the clock, its two words read so that they agree (detrytus
# isa.md 8.2), left whole in this thread's words where a call leaves its
# a1 and a2 (crates/trysys, more(0) and more(1)): the low word, then the
# high, which trystd's sys::ticks puts together.
ticks:
1:      csrr  t1, timeh
        csrr  t0, time
        csrr  t2, timeh
        bne   t1, t2, 1b
        sw    t0, 3(tp)
        sw    t1, 6(tp)
        ret

# rt$later: a1, a2 = the time a0 ticks from now (0 <= a0 < 3^27), its
# low and high words, as SYS_SLEEP takes a time: the clock
# read high, low, high, again until the high word held, and a low word
# that wraps carried into the high. Called with jal t6; clobbers t0.
rt$later:
1:      csrr  a2, timeh
        csrr  a1, time
        csrr  t0, timeh
        bne   a2, t0, 1b
        add   t0, a1, a0
        bge   t0, a1, 2f
        addi  a2, a2, 1
2:      mv    a1, t0
        jalr  zero, 0(t6)

# argc() and argv(): main's arguments, as start passed them.
argc:   la    t0, rt$argc
        lw    a0, 0(t0)
        ret
argv:   la    t0, rt$argc
        lw    a0, 3(t0)
        ret
envp:   la    t0, rt$argc
        lw    a0, 6(t0)
        ret

        .align 1
rt$more: .words 6                       # the first thread's own: a0 to a5
                                        # (syscall)
rt$argc: .word 0                        # argc, then argv, then envp
        .word 0
        .word 0

# strlen(s)
strlen: mv    t0, a0
1:      lt    t1, 0(t0)
        beqz  t1, 2f
        addi  t0, t0, 1
        j     1b
2:      sub   a0, t0, a0
        ret

# memcpy(dst, src, n) and memmove(dst, src, n): dst. tmove (detrytus
# isa.md 7.14) copies as through a temporary, whatever the overlap; it
# moves its registers, so it works on a copy of dst.
memmove:
memcpy: mv    t0, a0
        tmove t0, a1, a2
        ret

# memset(dst, byte, n): dst.
memset: mv    t0, a0
        tfill t0, a1, a2
        ret

# memcmp(a, b, n) and bcmp(a, b, n): below, at or above 0 as the first
# byte that differs is lower, the same or higher in a, an i32 held as
# its unsigned value, as the translated code holds every i32.
bcmp:
memcmp: add   t2, a0, a2
1:      bge   a0, t2, 2f
        lt    t0, 0(a0)
        lt    t1, 0(a1)
        bne   t0, t1, 3f
        addi  a0, a0, 1
        addi  a1, a1, 1
        j     1b
2:      li    a0, 0
        ret
3:      sub   a0, t0, t1
        li    t0, I32_MASK
        band  a0, a0, t0
        ret
