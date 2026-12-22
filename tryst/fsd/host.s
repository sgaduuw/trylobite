# The file server's test image (tests.tst, make tryst-test): the
# compiled tests, then stand-ins for what the server takes of its host,
# servers/fsd/fsd.s and fs_tryst.s, which sys.tst names. The buffers are
# real, and so are fs_tmove and fs_tfill, an instruction each; a system
# call or a leaf of fsd.s has no machine to run on here, so a test that
# reaches one fails by name rather than return a made-up answer.

        .include "tests.s"
        .include "../../include/layout.s"

        .equ  HOST_UNREACHED_LEN, 33

        .compress

fs_syscall:
fs_clock:
fs_sum:
fs_find:
fs_slot_verify:
fs_slot_add:
fs_slot_del:
fs_slot_resize:
        la    a0, host$unreached
        li    a1, HOST_UNREACHED_LEN
        j     tryst_panic

fs_tmove:
        mv    t0, a0
        tmove t0, a1, a2
        ret

fs_tfill:
        mv    t0, a0
        tfill t0, a1, a2
        ret

        .nocompress

host$unreached: .tryte 97, 32, 104, 111, 115, 116, 32, 99, 97, 108, 108, 32, 116, 104, 101, 32, 116, 101, 115, 116, 115, 32, 100, 111, 32, 110, 111, 116, 32, 109, 97, 107, 101

# As servers/fsd/fsd.s lays them out.
fs_sysw:    .words 6
fs_pathbuf: .words (PATH_MAX + 3) / 3
fs_words:   .words (PATH_MAX + 3) / 3
fs_runas:   .words SPAWNAS / 3
fs_key:     .words KEY_MAX
fs_found:   .words 3
