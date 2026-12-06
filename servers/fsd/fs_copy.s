# The file server's memcpy and memmove, alone in a file so that a test
# can assemble them without the server (tests/test_fsd_copy.py):
# servers/fsd/fsd.s includes them.

# memcpy(dst, src, n) and memmove(dst, src, n): dst. Every read and
# write of a file comes through them, and the Rust copies its keys,
# items and inodes with them at whatever alignment its layout of 8
# trytes to a unit gives. tmove (detrytus isa.md 7.14) copies the n
# trytes as through a temporary, whatever the overlap and wherever dst
# and src sit on words, and reads only the source's trytes. It moves its
# registers, so it works on a copy of dst and a0 comes back as it came.
# Clobbers t0, a1 and a2.
fs$memmove:
fs$memcpy:
        mv    t0, a0
        tmove t0, a1, a2
        ret
