# 2026-12-18 · trystd takes std's names (#223, PR 8)

**Why.** Through PRs 3 to 7 every trystd call with a binary integer in
it got a word twin (`getuid_w`), and the programs moved to the twins.
PR 8 deletes the binary forms, with the `print!` family, `write_fmt`
and the `Display` impls, and gives the twins std's names.

**Decision** (the plan, `docs/superpowers/plans/2026-12-10-programs-trynum.md`,
decisions 26 to 33).
- `say!`, `sayln!`, `esay!` and `esayln!` are the only way trystd
  prints. No program's output changed but two test programs':
  `tests/redges`', whose pins held each old form to its twin and went
  with them (plan, step 1), and `tests/rsay`', whose `Line::num` and
  `num_right` lines went with those two. The rename left string
  literals, and so output labels, alone.
- Fields a program reads are getters giving words (`ProcInfo`,
  `HartInfo`, `FsStats`, `Utc`). `Group::Of` holds a `Word`, and one
  past an `i32` is no group; `SocketAddrV4` takes and gives its port as
  one.
- `sys::ticks`, `sleep_until` and `alarm_until` keep a time as a
  `DWord` of the kernel's two words.
- `From<bool> for Word` gives 1 or 0, for exit codes and counts.
- The library's own calls stay on the start code's `sys`, `sysu`,
  `sys_more` and `word_at`, through crate-private `_i32` forms. Moving
  them to trysys touches the benchmark's hot path, so it is a PR of its
  own, 8b (the owner, decision 31): through trysys's six words at `tp`
  the benchmark's pipe reads and writes took 10.3M steps more than in
  registers, so 8b makes `read`, `write` and `brk` trysys entries of
  their own (decision 32).

**Measured** against 4a8b311, fresh caches, two runs each.

| | 4a8b311 | PR 8 |
|---|---|---|
| `make benchmark` steps | 153,399,364 | 154,226,750 (+0.54%) |
| all 104 programs, trytes | 2,111,200 | 2,058,168 (-53,032) |
| `int-binary` | 707 in 34 files | 581 in 33 files |
| `core-fmt` | 23 in 3 files | 0 |
| `fmt-macro` | 2 in 2 files | 0 |

96 programs shrank and 7 grew; `redges` most (-10,000), `vi` the
largest growth (+304). `rclock`, `redges`, `rsig` and `tcplimit` each
take a page fewer; none takes one more. trystd's 241 remaining
`int-binary` are recorded in docs/rust-subset.md (Recorded exceptions).
