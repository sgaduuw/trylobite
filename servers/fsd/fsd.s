# The file server (docs/filesystem.md): a process that owns the
# filesystem on the disk and answers other processes' calls to open,
# read, write, make and remove its files and directories. It is Rust,
# servers/fsd over crates/tryfs, which the host's disk tool shares;
# tools/server.py translates it into servers/fsd/fsd-rust.s, which this file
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
# The store into the lowest word of leaf page -FS_STACK_PAGES faults
# once, and the kernel maps every stack page down to it (rk_fault): the
# pages tools/server.py fits the deepest call in are all there before
# the first call, so none is taken while one is served, when the kernel
# might have none left to give.
fs_main:
        li    sp, USER_SP
        li    t0, V_USER - 9840 - FS_STACK_PAGES * PAGE
        sw    zero, 0(t0)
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

        .include "fs_sum.s"

        .include "fs_find.s"

        .include "fs_copy.s"

# memset(dst, byte, n): dst, by tfill, which stores the tryte n times
# (detrytus isa.md 7.14). Clobbers t0 and a2.
fs$memset:
        mv    t0, a0
        tfill t0, a1, a2
        ret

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
fs_found:   .words 3                   # and what it found, and the window's generation
fs_slots:   .words NWIN * FS_SLOT_STRIDE  # each window's slot array (fs_find.s)

        .include "fsd-rust.s"
fs_end: .word 0                        # where the image ends
        .equ  FS_PAGES, 1 + (fs_end - V_USER - 9841 + PAGE - 1) / PAGE
        .assert FS_PAGES <= 1 + LEAF_HALF, "the file server's image takes more pages than an address space has"
