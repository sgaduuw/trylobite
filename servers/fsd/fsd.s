# The file server (docs/filesystem.md): a process that owns the
# filesystem on the disk and answers other processes' calls to open,
# read, write, make and remove its files and directories. It has two
# sources of the same behaviour: tryst/fsd, in Tryst, which tools/server.py
# builds into servers/fsd/fsd-tryst.s (the default), and servers/fsd,
# Rust over crates/tryfs, which the host's disk tool shares, translated
# into servers/fsd/fsd-rust.s with the system-call entry (lib/rust-sys.s)
# ahead of it (FSD_IMPL=rust). This file includes the one in use after
# the start code and runtime it calls, through fsd-impl.s, which
# tools/server.py writes. It registers as "fs", protocol FS_PROTOCOL,
# before it takes its first call.
#
# Not a program on its own: a build includes it in a program's section.
# Its image takes more than one page, which its first word says
# (IMAGE_PAGES), so the build starts the next program's section
# FS_PAGES pages after this one's. Every label here starts with fs_, and
# every one the translation defines with fs$, since a build has one
# symbol table; tryst_panic, which fs_tryst.s defines for the Tryst
# section, is the one bare name (fs_tryst.s says why).

        .equ  FS_I32_MASK, 4294967295  # 2^32 - 1

        .org  V_USER + IMAGE_PAGES     # how many pages the image takes
        .word FS_PAGES
        .org  V_USER

        .compress
        .gp   USER_GP

# Start: a stack below the image, tp at the system-call entry's words,
# and the file server's entry, which never returns.
# The store into the lowest word of leaf page -FS_STACK_PAGES faults
# once, and the kernel maps every stack page down to it (rk_fault): the
# pages tools/server.py fits the deepest call in are all there before
# the first call, so none is taken while one is served, when the kernel
# might have none left to give.
fs_main:
        li    sp, USER_SP
        li    t0, V_USER - 9840 - FS_STACK_PAGES * PAGE
        sw    zero, 0(t0)
        la    tp, fs_sysw
        call  fs$fsd_main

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

# Word-aligned buffers, which neither Rust (sys.rs) nor Tryst (sys.tst, as
# extern statics) can lay out itself.
fs_sysw:    .words 6                   # a system call's a0 to a5, at tp
fs_pathbuf: .words (PATH_MAX + 3) / 3  # a path coming in, PATH_MAX + 1 trytes
fs_words:   .words (PATH_MAX + 3) / 3  # what goes out: stat's words, a name,
                                       # the current directory's path
fs_runas:   .words SPAWNAS / 3         # an FS_SPAWNAS record: at SA_RUNAS, the
                                       # ids spawnas is to run a program as
fs_key:     .words KEY_MAX             # a key fs_find looks for
fs_found:   .words 3                   # and what it found, and the window's generation
fs_slots:   .words NWIN * FS_SLOT_STRIDE  # each window's slot array (fs_find.s)

        .include "fsd-impl.s"
fs_end: .word 0                        # where the image ends
        .equ  FS_PAGES, 1 + (fs_end - V_USER - 9841 + PAGE - 1) / PAGE
        .assert FS_PAGES <= 1 + LEAF_HALF, "the file server's image takes more pages than an address space has"
