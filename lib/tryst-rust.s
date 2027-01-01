# What Rust linked into a Tryst program calls and the program has not: the
# memory routines LLVM calls for copies and comparisons without the source
# asking (detrytus docs/rust.md), and abort. tools/fs.py adds this with the
# Rust (TRYST_RUST).

        .equ  I32_MASK, 4294967295     # 2^32 - 1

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

# abort(): what a panic does, and LLVM's abort.
abort:  li    a1, RUST_PANIC
        li    a0, SYS_EXIT
        sys
