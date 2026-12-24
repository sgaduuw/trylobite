# 2026-12-23 · Programs in Tryst: `kill`, `sleep`, `xargs` and `top`

`bin/kill`, `bin/sleep`, `bin/xargs` and `bin/top` are Tryst. They brought
`tryst/trystd/signal.tst` (names, and `kill`), `process.tst` (`run`: start
a program and wait for it), and in `time` and `os` the clock in ticks, a
wait until it reaches a time, the load averages and a hart's use of its time.

**`process::run` takes the kernel's own argument block,** strings each ended
by a 0, not a builder as the Rust's `Command`. `xargs` makes that block once,
cuts it back to the command and its ARGs for each run, and copies each
word once. It looks a name up in `$PATH` as `Command` does. Descriptors of the
child's own, stopping and the signal that ended it wait for a program that
needs them, the shell most likely.

**Time in a `DWord`.** `sleep` counts nanoseconds in one, so the wait is a
sum and not seconds and a rest, and `top`'s shares need no halving to stay in
a word. `top` keeps the last screen's sample whole and takes the differences
as it draws.

**Differences.** `xargs` takes any character: the Rust read its input as
UTF-8 and so refused any past ASCII (`stream did not contain valid UTF-8`). `top` says every state in `ps`'s words, where it had `?` for a
stopped process and some others. `kill -l` exits with 1 if its output fails.
`sleep` reads the real clock again after an hour of ticks at most, where the
Rust did after 35 minutes.

**Measured** (one hart, seed 1, clock 1,800,000,000, less the same boot
with nothing typed). `words` is 1,000 words of 9 letters and `big` 9,000,
which takes two runs:

| | Rust, trytes | Tryst | Steps of | Rust | Tryst |
| --- | ---: | ---: | --- | ---: | ---: |
| `kill` | 8,802 | 4,317 | `/bin/kill -l` | 310,244 | 285,063 |
| | | | `/bin/kill -USR1 99` | 331,250 | 342,972 |
| `sleep` | 5,334 | 2,040 | `sleep 0` | 212,739 | 232,922 |
| `xargs` | 15,193 | 5,700 | `xargs fail < words` | 1,790,716 | 1,957,318 |
| | | | `xargs fail < big` | 12,365,024 | 13,713,102 |
| `top` | 12,518 | 6,933 | `top -n 1` | 397,454 | 404,594 |

`xargs` and `top` share the process's own page now, so each takes a page
less (`tests/test_program_pages.py`).
