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
_start: la    tp, rt$more              # the first thread's own words (syscall, sys)
        la    t0, rt$argc              # its environment, for trystd's env
        sw    a2, 6(t0)
        mv    s1, a0
        mv    s2, a1
        li    t0, 4                    # room for argc pointers, in words
        mul   t1, a0, t0
        addi  t1, t1, 2
        li    t0, 3
        div   t1, t1, t0
        mul   t1, t1, t0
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
# entry Rust shares with the servers, over six words at tp (#241).
        .include "rust-sys.s"

# exit(code): end the program; code is an i32.
exit:   li    t0, I32_SIGN
        bxor  a0, a0, t0
        sub   a1, a0, t0
        li    a0, SYS_EXIT
        sys

# write(fd, buf, n) and read(fd, buf, n): how many bytes, or a negative
# error, as an isize (held as its unsigned 32-bit value).
write:  li    t0, SYS_WRITE
        j     1f
read:   li    t0, SYS_READ
1:      mv    t3, a0                   # kept: the kernel makes a descriptor
        mv    t4, a1                   # call a SYS_CALL in the registers,
        mv    t5, a2                   # so a1 to a3 come back changed
2:      mv    a0, t0                   # again after a signal's E_INTR (sysu),
        mv    a1, t3                   # as when a console read ends for a
        mv    a2, t4                   # Ctrl-C caught or a stop
        mv    a3, t5
        sys
        li    t1, E_INTR
        beq   a0, t1, 2b
        li    t0, I32_MASK
        band  a0, a0, t0
        ret

# brk(end): the break, the first address past the heap, once it reaches
# end (SYS_BRK; BRK_QUERY asks), or a negative error, as an isize.
brk:    mv    a1, a0
        li    a0, SYS_BRK
        sys
        li    t0, I32_MASK
        band  a0, a0, t0
        ret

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

# sys(n, a, b, c, d, e): system call n with a to e in a1 to a5, each an
# i32 taken signed (so -1 is FOR_SELF, not 2^32 - 1), and an address
# below 2^31 as it is: a0, read as an i32 (sys) or whole as an i64
# (sysw, below). sysu(n, a, b, c, d, e) is the same
# with a to e taken unsigned, for an IPv4 address of 2^31 or more. What
# the call leaves in a1 to a3 is kept for sys_more(k) (crates/trystd),
# in the first three of the six words at tp, which syscall uses whole:
# each thread's own, so that threads calling at once do not take each
# other's (rt$more for the first, which _start points tp at; trystd's
# thread::spawn gives each other its own).
# The result goes back as the two limbs Rust returns an i64 in (detrytus
# abi.md 2.3, rust.md, Wide integers): a0's low 32 bits in a0, the rest
# in a1. An i32 result reads a0 alone, so sys and sysw are one entry,
# told apart only by what trystd declares each to return (sys::call and
# sys::call_w). Until #221 every result was cut to its low 32 bits.
sysw:
sys:    li    t0, I32_SIGN
        bxor  a1, a1, t0
        sub   a1, a1, t0
        bxor  a2, a2, t0
        sub   a2, a2, t0
        bxor  a3, a3, t0
        sub   a3, a3, t0
        bxor  a4, a4, t0
        sub   a4, a4, t0
        bxor  a5, a5, t0
        sub   a5, a5, t0
sysu:   mv    t1, a0
        mv    t2, a1                   # kept, as a descriptor call
        mv    t3, a2                   # (SYS_IOCALL) comes back with its
        mv    t4, a3                   # registers made a SYS_CALL's
        mv    t5, a4
        mv    t6, a5
1:      sys
        li    t0, E_INTR               # a caught signal cut it short: its
        bne   a0, t0, 2f               # handler has run, and the call had
        mv    a0, t1                   # not happened, so it goes again, as
        mv    a1, t2                   # with SA_RESTART
        mv    a2, t3
        mv    a3, t4
        mv    a4, t5
        mv    a5, t6
        j     1b
2:      sw    a1, 0(tp)
        sw    a2, 3(tp)
        sw    a3, 6(tp)
        li    t0, I32_MASK
        band  t1, a0, t0               # the low 32 bits
        sub   a1, a0, t1
        li    t2, 4294967296           # 2^32: exact, the low bits are gone
        div   a1, a1, t2
        band  a1, a1, t0               # the rest, as an i64's high limb
        mv    a0, t1
        ret

# clock(): the time of day (SYS_CLOCK), split for Rust, whose i64 is
# two limbs: the seconds' low 32 bits as a u32; after it, sys_more(0)
# is their high part (the seconds >> 32, an i32) and sys_more(1) the
# microseconds. Both go in the calling thread's own words at tp, as
# sys leaves its results, not in the first thread's (rt$more): another
# thread's clock would otherwise be read from junk, and would overwrite
# what the first thread's last call left.
clock:  li    a0, SYS_CLOCK
        sys
        li    t0, I32_MASK
        band  t1, a0, t0
        sub   a0, a0, t1
        li    t2, 4294967296           # 2^32: exact, the low bits are gone
        div   a0, a0, t2
        sw    a0, 0(tp)
        sw    a1, 3(tp)
        mv    a0, t1
        ret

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

# alarm_ticks(n, how): SYS_ALARM n ticks from now, n a u32: the time
# to ring at is two words, made here as sleep_ticks makes its own.
alarm_ticks:
        mv    a3, a1
        jal   t6, rt$later
        li    a0, SYS_ALARM
        sys
        ret

# sys_more(k): a1 (k = 0), a2 or a3 as the last sys or sysu left it,
# as an i32.
sys_more:
        li    t0, 3
        mul   a0, a0, t0
        add   t0, tp, a0
        lw    a0, 0(t0)
        li    t0, I32_MASK
        band  a0, a0, t0
        ret

# word_at(address): the word at an aligned address, as an i32, such as
# one of the ST_ words stat leaves.
word_at:
        lw    a0, 0(a0)
        li    t0, I32_MASK
        band  a0, a0, t0
        ret

# word_split(address): the word at an aligned address whole, which may
# not fit an i32 (a count of ticks, a low word of the clock): a0 = its
# low 32 bits, and sys_more(0) the rest (rt$split).
word_split:
        lw    a0, 0(a0)
        j     rt$split

# word_put(address, low, high): store the word high * 2^32 + low at an
# aligned address, low a u32 and high an i32: word_split the other way,
# for the times utimes takes.
word_put:
        li    t0, I32_SIGN
        bxor  a2, a2, t0
        sub   a2, a2, t0
        li    t0, 4294967296
        mul   a2, a2, t0
        add   a2, a2, a1
        sw    a2, 0(a0)
        ret

# ticks(): the clock, its two words read so that they agree (detrytus
# isa.md 8.2): a0 = the low word's low 32 bits, and in this thread's
# words (sys_more) the rest of the low word, then the high word, which
# trystd's sys::ticks puts together.
ticks:
1:      csrr  t1, timeh
        csrr  a0, time
        csrr  t2, timeh
        bne   t1, t2, 1b
        sw    t1, 3(tp)
# rt$split: a0 = the word a0's low 32 bits, 0 .. 2^32 - 1, and the rest,
# floor(a0 / 2^32), in this thread's first word (sys_more(0)). Past +H27
# a low word of the clock is negative, down to -H27, where the word
# less its low bits is below the smallest word and would wrap: the
# quotient and remainder of the word itself, floored, cannot.
rt$split:
        li    t2, 4294967296           # 2^32
        div   t1, a0, t2               # toward 0,
        rem   a0, a0, t2               # with the low word's sign
        bgez  a0, 2f
        addi  t1, t1, -1               # floored, so the low bits are
        add   a0, a0, t2               # 0 .. 2^32 - 1
2:      sw    t1, 0(tp)
        ret

# sleep_until(low, high): SYS_SLEEP until the time high * 2^32 + low,
# low a u32 and high an i32: a Rust i64 of ticks (rt$wide).
sleep_until:
        jal   t6, rt$wide
1:      li    a0, SYS_SLEEP            # until then, a signal or not
        sys
        li    t0, E_INTR
        beq   a0, t0, 1b
        ret

# alarm_until(low, high): SYS_ALARM at that time, given as sleep_until's,
# for a NOTE_ALARM notice from receive (ALARM_NOTICE, not a signal).
alarm_until:
        jal   t6, rt$wide
        li    a3, ALARM_NOTICE
        li    a0, SYS_ALARM
        sys
        ret

# rt$later: a1, a2 = the time a0 ticks from now (0 <= a0 < 3^27), its
# low and high words, as SYS_SLEEP and SYS_ALARM take a time: the clock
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

# rt$wide: a1, a2 = the time a Rust i64 gives as its halves, a0 the low
# 32 bits and a1 the high (each as Rust passes a u32), in the two words
# SYS_SLEEP and SYS_ALARM take. The high half, an i32, is worth 2^32
# each: mul and mulh give that product as its two words (detrytus isa.md
# 7.1), and the low half, under a word, carries into the high word when
# the low one wraps. Called with jal t6; clobbers t0, t1.
rt$wide:
        li    t0, I32_SIGN
        bxor  a1, a1, t0
        sub   a1, a1, t0
        li    t0, 4294967296
        mulh  a2, a1, t0
        mul   t1, a1, t0
        add   a1, t1, a0
        bge   a1, t1, 1f
        addi  a2, a2, 1
1:      jalr  zero, 0(t6)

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
                                        # (syscall), a1 to a3 (sys)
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
