# The file server (docs/filesystem.md): a process that owns the
# filesystem on the disk and answers other processes' calls to open,
# read, write, make and remove its files and directories. It is Rust,
# user/rust/fsd over lib/rust/tryfs, which the host's disk tool shares;
# tools/server.py translates it into user/fsd-rust.s, which this file
# includes after the start code and runtime the Rust calls. It registers
# as "fs", protocol FS_PROTOCOL, before it takes its first call.
#
# Not a program on its own: a build includes it in a program's section.
# Its image takes more than one page, which its first word says
# (IMAGE_PAGES), so the build starts the next program's section
# FS_PAGES pages after this one's. Every label here starts with fs_, and
# every one the translation defines with fs$, since a build has one
# symbol table.

        .equ  FS_I32_MASK, 4294967295  # 2^32 - 1
        .equ  FS_I32_SIGN, 2147483648  # 2^31

        .org  V_USER + IMAGE_PAGES     # how many pages the image takes
        .word FS_PAGES
        .org  V_USER

        .compress
        .gp   USER_GP

# Start: a stack below the image, and the Rust, which never returns.
fs_main:
        li    sp, USER_SP
        call  fs$fsd_main

# fs_exit(code): end, with code, an i32.
fs_exit:
        li    t0, FS_I32_SIGN
        bxor  a0, a0, t0
        sub   a1, a0, t0
        li    a0, SYS_EXIT
        sys

# A Rust abort: a panic. The server cannot go on.
fs$abort:
        li    a1, E_IO
        li    a0, SYS_EXIT
        sys

# fs_sys(n, a1, a2, a3, a4, a5): system call n, each argument an i32 the
# Rust holds as its unsigned value, made signed here: a0, as an i32.
# What the call left in a1 to a5 waits in fs_more_w for fs_more.
fs_sys:
        li    t0, FS_I32_SIGN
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
        sys
        la    t0, fs_more_w
        sw    a1, 0(t0)
        sw    a2, 3(t0)
        sw    a3, 6(t0)
        sw    a4, 9(t0)
        sw    a5, 12(t0)
        li    t0, FS_I32_MASK
        band  a0, a0, t0
        ret

# fs_more(k): a1 (k = 0) to a5 (k = 4) as the last fs_sys left it, an i32.
fs_more:
        li    t0, 3
        mul   a0, a0, t0
        la    t0, fs_more_w
        add   t0, t0, a0
        lw    a0, 0(t0)
        li    t0, FS_I32_MASK
        band  a0, a0, t0
        ret

# fs_clock(out): the time of day, whole words: the seconds at out and
# the microseconds at out + 3.
fs_clock:
        mv    t1, a0
        li    a0, SYS_CLOCK
        sys
        sw    a0, 0(t1)
        sw    a1, 3(t1)
        ret

# fs_sum(p, n, skip, out): the sum (lib/rust/tryfs/src/sum.rs) of any
# block over the n words from p, word skip counted as 0 (where the
# block keeps the sum: N_SUM in a node, SB_SUM in the superblock), as a
# word at out. s = 2s + w wraps in a register just as sum.rs keeps it
# within a word, so this is the same sum in a few steps a word instead
# of 64-bit arithmetic's hundreds.
fs_sum:
        li    t0, 0                    # t0: the sum
        li    t1, 0                    # t1: the word's index
        mv    t3, a2                   # t3: the word counted as 0
        beqz  a1, 3f
1:      lw    t2, 0(a0)
        bne   t1, t3, 2f
        li    t2, 0
2:      add   t0, t0, t0
        add   t0, t0, t2
        addi  a0, a0, 3
        addi  t1, t1, 1
        blt   t1, a1, 1b
3:      sw    t0, 0(a3)
        ret

# fs_find(node, key, n, strict, out): in the leaf whose first word is at
# node, the first item whose key is the n words at key or more (more
# with strict), as lib/rust/tryfs/src/node.rs's find: its position, or
# where the items end, at out, and 1 at out + 3 if its key is key. The
# Rust takes dozens of steps an item, masking and splitting every
# number; this takes a few.
fs_find:
        addi  sp, sp, -3
        sw    a4, 0(sp)                # out, while a4 compares
        lw    t0, 3 * N_USED(a0)
        addi  t0, t0, N_ITEMS          # t0: where the items end
        li    t1, N_ITEMS              # t1: the item's position
1:      bge   t1, t0, 8f
        li    t2, 3
        mul   t2, t2, t1
        add   t2, t2, a0               # t2: the item's first word
        lw    t3, 3 * IT_KLEN(t2)      # t3: its key's length
        min   t4, t3, a2               # t4: words to compare
        addi  t5, t2, 3 * IT_KEY       # t5: its key
        mv    t6, a1                   # t6: the key looked for
2:      beqz  t4, 4f
        lw    a5, 0(t5)
        lw    a4, 0(t6)
        blt   a5, a4, 6f               # less: on to the next
        bgt   a5, a4, 7f               # more: here
        addi  t5, t5, 3
        addi  t6, t6, 3
        addi  t4, t4, -1
        j     2b
4:      blt   t3, a2, 6f               # a shorter key comes first
        bgt   t3, a2, 7f
        bnez  a3, 6f                   # the same: past it when strict
        li    t2, 1
        j     9f
6:      lw    t4, 3 * IT_VLEN(t2)
        add   t1, t1, t3
        add   t1, t1, t4
        addi  t1, t1, IT_KEY
        j     1b
8:      mv    t1, t0                   # none: where the items end
7:      li    t2, 0
9:      lw    a4, 0(sp)
        addi  sp, sp, 3
        sw    t1, 0(a4)
        sw    t2, 3(a4)
        ret

# memcpy(dst, src, n) and memmove(dst, src, n): dst. Blocks are copied
# with these too, and the Rust copies and clears its keys and items with
# them often, so they go a word (3 trytes) at a time where dst and src
# line up alike (a word at A is A - 1 to A + 1, A a multiple of 3), else
# a tryte at a time.
fs$memmove:
        blt   a1, a0, 8f               # dst above src: copy from the end
fs$memcpy:
        mv    t0, a0
        add   t2, a1, a2               # t2: src's end
        sub   t1, a0, a1
        li    a3, 3
        rem   t1, t1, a3
        bnez  t1, 4f                   # they do not line up: trytes
1:      bge   a1, t2, 7f               # trytes until src + 1 is a word
        addi  t1, a1, 1
        rem   t1, t1, a3
        beqz  t1, 2f
        lt    t1, 0(a1)
        st    t1, 0(t0)
        addi  a1, a1, 1
        addi  t0, t0, 1
        j     1b
2:      addi  a4, t2, -3               # words while 3 trytes are left
3:      blt   a4, a1, 5f
        lw    t1, 1(a1)
        sw    t1, 1(t0)
        addi  a1, a1, 3
        addi  t0, t0, 3
        j     3b
4:
5:      bge   a1, t2, 7f               # the last few, a tryte at a time
        lt    t1, 0(a1)
        st    t1, 0(t0)
        addi  a1, a1, 1
        addi  t0, t0, 1
        j     5b
7:      ret
8:      add   t0, a0, a2               # backwards, a tryte at a time
        add   a1, a1, a2
9:      beq   t0, a0, 7b
        addi  t0, t0, -1
        addi  a1, a1, -1
        lt    t1, 0(a1)
        st    t1, 0(t0)
        j     9b

# memset(dst, byte, n): dst. A word of three such trytes at a time.
fs$memset:
        mv    t0, a0
        add   t2, a0, a2
        li    a3, 3
1:      bge   t0, t2, 4f               # trytes until t0 + 1 is a word
        addi  t1, t0, 1
        rem   t1, t1, a3
        beqz  t1, 2f
        st    a1, 0(t0)
        addi  t0, t0, 1
        j     1b
2:      li    t1, 19683                # the word: byte in each tryte
        mul   a4, a1, t1
        add   a4, a4, a1
        mul   a4, a4, t1
        add   a4, a4, a1
        addi  a5, t2, -9
3:      blt   a5, t0, 5f               # nine trytes a turn
        sw    a4, 1(t0)
        sw    a4, 4(t0)
        sw    a4, 7(t0)
        addi  t0, t0, 9
        j     3b
5:      bge   t0, t2, 4f
        st    a1, 0(t0)
        addi  t0, t0, 1
        j     5b
4:      ret

# memcmp(a, b, n) and bcmp(a, b, n): below, at or above 0 as the first
# tryte that differs is lower, the same or higher in a, as an i32.
fs$bcmp:
fs$memcmp:
        add   t2, a0, a2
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
        li    t0, FS_I32_MASK
        band  a0, a0, t0
        ret
        .nocompress

# Word-aligned buffers, which Rust cannot lay out itself (sys.rs).
fs_more_w:  .words 5                   # a1 to a5 of the last call
fs_pathbuf: .words (PATH_MAX + 3) / 3  # a path coming in, PATH_MAX + 1 trytes
fs_words:   .words (PATH_MAX + 3) / 3  # what goes out: stat's words, a name,
                                       # the current directory's path
fs_runas:   .words SPAWNAS / 3         # an FS_SPAWNAS record: at SA_RUNAS, the
                                       # ids spawnas is to run a program as
# The kernel reads spawnas' RA_ record only when it lies wholly in one
# page (mm.rs, run_as_record: E_FAULT otherwise), so a record that came
# to straddle a page boundary as the image grew would fail every spawn.
# The image's pages start at V_USER - 9841 + k * PAGE, as USER_LOW's do.
        .equ  FS_RA_AT, fs_runas + SA_RUNAS + RA_UID - 1 - (V_USER - 9841)
        .assert FS_RA_AT / PAGE == (FS_RA_AT + RUNAS - 1) / PAGE, "the file server's spawnas record crosses a page"
fs_key:     .words KEY_MAX             # a key fs_find looks for
fs_found:   .words 2                   # and what it found

        .include "fsd-rust.s"
fs_end: .word 0                        # where the image ends
        .equ  FS_PAGES, 1 + (fs_end - V_USER - 9841 + PAGE - 1) / PAGE
        .assert FS_PAGES <= 1 + LEAF_HALF, "the file server's image takes more pages than an address space has"
