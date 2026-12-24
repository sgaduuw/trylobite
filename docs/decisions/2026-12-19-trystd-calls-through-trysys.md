# 2026-12-19 · trystd calls through trysys (#223, PR 8b)

**Why.** PR 8 left the library's own calls on the start code's `sys`,
`sysu`, `sys_more` and `word_at`, as crate-private `_i32` forms, so
that the port would land with its own measurement (the plan,
decision 31). #241's check 2 asks that every call go through trysys.

**Decision** (the plan, decisions 32 and 35).
- Every call goes through `trysys::call` and `more`, in whole words,
  but `read`, `write` and `brk`, which move from the start code to
  `lib/rust-sys.s` as register entries: a descriptor, an address and a
  length each fit 32 bits, and the pipes' reads and writes are the
  benchmark's hot path. `thread::sleep`'s tick sleep stays the one
  exception (decision 19).
- trysys declares those three with their register types, and trystd
  calls them with the `i32` descriptor and the lengths it holds. With
  descriptors as words and word-typed entries the benchmark was +0.82%
  and `bin/su` left its page; every conversion between an `i32` and a
  word costs steps in the translated code. Descriptors move to words
  once the translator is faster (#112).
- The `_i32` forms and the start code's `sys`, `sysu`, `sys_more`,
  `word_at`, `word_split`, `word_put`, `alarm_ticks` and `alarm_until`
  are gone.

**Measured** against PR 8 rebased onto 8bfac25 (c74a49b), fresh caches,
two runs each.

| | PR 8 | PR 8b |
|---|---|---|
| `make benchmark` steps | 154,226,751 | 153,970,196 (-0.17%) |
| all 104 programs, trytes | 2,059,008 | 2,095,708 (+36,700) |
| `int-binary` | 581 in 33 files | 444 in 31 files |

84 programs grew, most by the six words each call stores; `rstd`, `rsig`,
`redges` and `renv` most. `redges` and `rsig` take back the page PR 8
saved them; no program of `bin/` or `sbin/` takes one more.
