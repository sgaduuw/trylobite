# 2026-12-04 · Times are two words

detrytus#94: `time` was one word, and every compare value a word too,
so once the clock passed +H27 (3,812,798,742,493 ticks, some 44 days of
idle time at a microsecond a tick) the timer stayed pending for good:
each return to user mode trapped again, a sleep set across +H27 ended
at once, and an alarm set past it read as `NO_ALARM`. detrytus#95
(spec 0.13, pinned at 4e7f28a) made `time` a 54-trit count read as two
words, `timeh` × 3^27 + `time`, with a two-word compare (`stimecmph`)
and a two-word `wrs` deadline, low-word software behaving as before at
every tick. Eelco decided that times are two words through the system
call ABI as well, not a wrap-aware one-word time with a 44-day horizon
of its own (Dax designed the change list).

- **What is a pair.** Every deadline: each slice's end (`PCB_SLICE`,
  `PCB_SLICEH`), the earliest sleeper's time (`next_wake`,
  `next_wakeh`), when the next load sample is due (`next_load`,
  `next_loadh`, which Dax's list missed: past +H27 its one word could
  not hold the next sample's time, and every pick caught up the load
  again), an alarm (`PCB_ALARM`, `PCB_ALARMH`) and a sleeper's time
  (its saved a1 and a2). The Rust compares them as `word::Time`, whose
  derived order is the high words' and then the low; the assembly in
  `resume` compares the high words first. `slice_end` (kernel/sched.s)
  makes now + `QUANTUM` with the carry, for `pick`, `on_timer` and
  `timer_on`. The kernel writes `stimecmp` and `stimecmph` only with
  interrupts off, so the two plain writes go in either order (isa.md
  8.4), never the three-write sequence.
- **What stays a word.** Lengths: the ticks a process ran (`PCB_RAN`
  to `PCB_CPU`), a hart's stretches in user mode and idle, which the
  assembly takes with `sub`, exact across the wrap. The accumulators
  (`PCB_CPU`, `hart_user`, `hart_idle`) outgrow a word only after 44
  days of one process's or hart's time: a sibling, not a hang, left.
- **The ABI.** `sleep(low, high)` and `alarm(low, high, how)`: the
  time's two words in `a1` and `a2`, both calls alike, and alarm's kind
  moves from `a2` to `a3`. The rejected order, `alarm(low, how, high)`,
  kept `how` where it was but would have split the time across `a1` and
  `a3`; no caller outside the repository exists, and every caller
  changes anyway. trystd's API was already `i64`; `lib/rust/start.s`
  makes the words (`rt$wide`: the high half times 2^32 with `mul` and
  `mulh`, then the low half with the carry; `rt$later`: now plus n) and
  `ticks` gives both back, which `sys::ticks` joins. An `i64` holds
  every time the emulator counts (it stops at 3^39 - 1); a machine
  counting all 54 trits would outgrow it after some 290,000 years at a
  microsecond a tick.
- **No alarm.** The record's "0 means none" needed both words: an
  alarm at exactly 3^27 has a low word of 0. `Proc::alarm` and
  `set_alarm` are the one place that decides: both words 0 is none, an
  alarm for time 0 is kept as 1 (both long past), and a time below 0
  cancels, `NO_ALARM` with a high word of 0 among them.
- **The load averages' catch-up.** Crossing +H27 in a test means
  sleeping some 3.8 x 10^12 ticks, and the first pick after it caught
  up every `LOAD_PERIOD` one at a time, some 1,400 steps each: about a
  billion steps, a real cost for a machine idle that long too. Once the
  three averages are 0, the periods before the last cannot change them,
  so `sample_load` passes those in strides of 3^12, 3^9, 3^6 and 3^3
  periods; the averages come out the same.
- **A `Time` stays in registers.** riscv32 returns a value over 8 bytes
  through memory, and the translation reaches memory a byte at a time,
  so a `Time` (16 bytes) or an `Option<Time>` (24) handed back from a
  function is costly: `alarm` took 1,229 ticks against `getpid`'s 359,
  long enough that the 1,000 ticks between an alarm and the alarm that
  replaces it in `tests/test_ipc.py` ran out and the first rang. Every
  small helper that makes or takes one is `#[inline(always)]`
  (`Time::now`, `plus`, `Proc::time`, `alarm`, `set_alarm`, sched.rs's
  `next_wake`, `next_load`): `alarm` takes 530 ticks, and the kernel's
  code is 1,044 trytes smaller.
- **A negative low word splits differently.** Before 0.13 the low word
  was never negative; past +H27 it starts at -H27. `ticks` split it as
  `word_split` did, the word less its low 32 bits, divided by 2^32,
  and near -H27 that difference is below the smallest word and wraps
  (-888 x 2^32 came back as 887). It takes the quotient and remainder
  of the word itself now, floored (`rt$split`, which `word_split` shares
  since the reporting change, below). `clock` still splits its own way,
  for Unix seconds are not that negative, but it leaves its results in
  the calling thread's words at `tp`, as `sys` does (#186).
  Found by `tests/rtime.rs`, whose sleep across +H27 seemed to last 44
  days.
- **The IP server's deadlines.** `user/ipd.s` keeps four: the ping's
  (`ip_pdead`), a send's ARP wait (`ip_sdead`), each receive's time
  limit (the `ip_udead` table) and each connection's time to send again
  (`IT_DEAD`), each with a high word now (`ip_pdeadh`, `ip_sdeadh`,
  `ip_udeadh`, `IT_DEADH`, which makes a connection record 102 trytes).
  "None" stays both words 0, so every clear of `IT_DEAD` clears both.
  `ip_later` makes now plus n, `ip_min` keeps the earliest pair for
  `ip_rearm`, which starts from a high word no deadline has
  (`IPD_NEVER`) and cancels the alarm if that is what is left. Its
  lengths stay low words: a ping's round trip (`ip_start`), a segment's
  (`IT_RTSENT`, whose 0 for "none" a time whose low word is 0 meets once
  every 3^27 ticks, losing one sample), and the clock that seeds a
  connection's first sequence number.
- **What the kernel reports.** `info` gives `SI_TIMEH` (42, `SYSINFO`
  45) and `hartinfo` `HI_TIMEH` and `HI_STARTEDH` (12 and 15,
  `HARTINFO` 18), which trystd's `Words::time_i64` joins for
  `os::info().time()`, `os::hart` and bin/top. A hart's stretch under
  way is a length from a low word, taken with `word::elapsed`, which
  wraps as `sub` does. trystd's `word_split` splits a negative low word
  near -H27 too now, so it shares `ticks`'s split (`rt$split`), which
  also leaves the rest in the calling thread's words, where `sys_more`
  reads it, rather than the first thread's (`clock` did write the
  first thread's until #186, which `tests/rclock.rs` pinned, and
  `tests/tstthreadclock.tst` since 2027-01-01).
  Not done: the accumulators (`PCB_CPU`, `hart_user`, `hart_idle`). A
  hart idle nearly all the time adds about as many ticks to `hart_idle`
  as the clock counts, so it should pass the largest word about when an
  idle machine passes +H27 (reasoned, not measured), and top's idle
  share would be wrong after that. A sibling, not a hang.

**Tests** (`tests/test_wide_time.py`, each on 1 and 3 harts, each seen
red first): the timer keeps its slices past +H27; a sleep across +H27
and one past it wake on time; an alarm set past +H27 rings as late as
one at boot; trystd (`tests/rtime.rs`) keeps ticks, sleep_until,
sleep_ticks, alarm, cancel_alarm and what info and hartinfo report;
and the IP server's receive and ping time limits end on time past
+H27. `tests/test_sysinfo.py`: a long idle costs the load averages few
steps. Every assembly caller of sleep and alarm in the tests sets the
new words.

After Granny's review, mutants guide the tests where a carry or a
compare across +H27 could be lost: the timer test spins from three
slices short to three past and allows 9 interrupts (5 counted; 16 with
`slice_end`'s carry taken out); a sleeper beside a spinner whose slice
ends past +H27 wakes first (`resume` keeping the slice when its high
word is the greater wakes it late); an alarm set short of +H27 to ring
past it rings then, not before (`rt$later`); and an IP receive set short
of +H27 lasts its limit (`ip_later`). Each mutant fails its test, on 1
and 3 harts. `ip_ttime`'s carry (a TCP resend time across +H27) is the
one no test crosses. `test_sleep_waits_for_the_clock_and_is_not_a_deadlock`
lost its early-wake flag to the second sleep's argument; it keeps it in
`s2` now, and fails when every sleep returns at once.
