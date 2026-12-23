# tryst_brk(end): make the heap reach the address end, and give where it
# ends now, or a negative error (detrytus docs/abi.md, section 3): the
# kernel's own answer, whole pages at a time. BRK_QUERY is the 0 that
# only asks. tools/fs.py adds this to a Tryst program with a heap.

        .compress
tryst_brk:
        mv    a1, a0
        li    a0, SYS_BRK
        sys
        ret
        .assert BRK_QUERY == 0, "tryst_brk asks with 0"
        .nocompress
