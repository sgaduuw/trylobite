# 2026-12-25 · The Rust examples go, and the benchmark sorts in Tryst

`bin/rfact`, `bin/rsort` and `bin/rsqrt` showed that a Rust program ran
here at all, on double words, the heap and the floats. Most programs
of `/bin` are in Tryst now, `sort` among them, so they showed nothing any
more. What they used of trynum and trystd, for the programs still in
Rust, has tests of its own: `tests/rsay.rs`, `tests/rheap.rs` and
`tests/rfloat.rs`. `bin/rthreads` stays
until the work on threads (#234) is done.

`make benchmark` ran `rsort`, and now runs `sort`. The same 10,000 lines,
with the same count from `wc` at the end, take 76,542,039 steps where
they took 140,327,601 (detrytus 638349b). **A figure from before this
change does not compare with one after it.**
