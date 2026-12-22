# The Tryst file server's copy and fill, alone in a file so that a test
# image can assemble them without the server (tryst/fsd/host.s): the
# Tryst build's include, fsd-impl.s, names it after fs_tryst.s
# (tools/server.py, write_impl). tryst/fsd/sys.tst names them as extern
# fns in place of fsd.s's fs$memmove and fs$memset, whose `$` names Tryst
# cannot write.

        .compress

# fs_tmove(dst, src, n): the n trytes from src to dst, as through a
# temporary, whatever the overlap (detrytus isa.md 7.14). tmove moves
# its registers, so it works on a copy of dst. Clobbers t0, a1 and a2.
fs_tmove:
        mv    t0, a0
        tmove t0, a1, a2
        ret

# fs_tfill(dst, c, n): n trytes c from dst. Clobbers t0 and a2.
fs_tfill:
        mv    t0, a0
        tfill t0, a1, a2
        ret

        .nocompress
