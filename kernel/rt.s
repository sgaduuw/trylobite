# What the kernel's compiled code calls that its compilers do not write:
# where a panic ends, for the Rust (kernel/rust/trykern) and the Tryst
# (tryst/kernel), and the memory routines LLVM calls by name. Each tryte is
# copied as it is, so these serve code points (up to 9,841) as well as
# bytes.

# abort(): a panic in Rust is a kernel panic.
abort:  la    gp, kgp
        li    sp, kstack_mid           # this hart's kernel stack (kernel/data.s):
        shi   t0, tp, 7                # hart 0's top, 2187 trytes a hart
        add   sp, sp, t0
        la    a0, msg_rpanic
        call  kputs
        li    a0, 99
        j     halt

# k$tryst_panic(message, length): a panic in the kernel's Tryst (tryst/kernel),
# a failed check of its own among them, is a kernel panic too, and says
# what failed.
k$tryst_panic:
        la    gp, kgp
        li    sp, kstack_mid           # this hart's kernel stack (kernel/data.s):
        shi   t0, tp, 7                # hart 0's top, 2187 trytes a hart
        add   sp, sp, t0
        mv    s0, a0
        mv    s1, a1
        la    a0, msg_tpanic
        call  kputs
        mv    a0, s0
        mv    a1, s1
        call  kputs_upto               # no message is empty
        li    a0, '\n'
        call  kputc
        li    a0, 99
        j     halt

# kstore_rel(at, w): store w at at after every store before it (detrytus
# isa.md 5.5, rule 2): a page table entry, which harts read without PAGES,
# after the page it maps was cleared or filled (space.tst, put).
kstore_rel:
        fence w, w
        sw    a1, 0(a0)
        ret

# fetch_add(at, by): add by to the word at at in one step, whoever else
# adds to it; what it was. The handle counts (desc.tst, count), which
# every process's descriptor changes move under that process's own D.
fetch_add:
        amoadd a0, a1, (a0)
        ret

# memcpy(dst, src, n) and memmove(dst, src, n): dst. Most of what
# servers copy between processes is whole disk blocks (ipc.tst, copy_mem).
# tmove (detrytus isa.md 7.14) copies the n trytes as through a
# temporary, whatever the overlap and wherever the ends sit on words. It
# moves its registers, so it works on a copy of dst and a0 comes back as
# it came. Clobbers t0, a1 and a2.
memmove:
memcpy: mv    t0, a0
        tmove t0, a1, a2
        ret

# memset(dst, byte, n): dst, by tfill, which stores the tryte n times
# (a page or a process record cleared). Clobbers t0 and a2.
memset: mv    t0, a0
        tfill t0, a1, a2
        ret

# memcmp(a, b, n) and bcmp(a, b, n): below, at or above 0 as the first
# tryte that differs is lower, the same or higher in a, an i32 held as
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
        li    t0, 4294967295           # 2^32 - 1
        band  a0, a0, t0
        ret
