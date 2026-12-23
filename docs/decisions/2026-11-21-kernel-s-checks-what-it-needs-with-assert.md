# 2026-11-21 · kernel.s checks what it needs with `.assert`

detrytus gained `.assert E, "MESSAGE"` with `defined(NAME)`, so
`include/kernel.s` now says in its own words that it is included by a
build rather than run, instead of relying on the first undefined symbol
and the comment beside it. It also checks that `NPROG` is 1 to 6.
