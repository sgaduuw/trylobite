# 2026-12-03 · A slice starts when a thread is dispatched

Refines 2026-11-21, "A timer slice starts when a process is resumed".
That entry meant a dispatched thread to have a whole `QUANTUM` from the
scheduling decision, but `resume` armed `stimecmp` at now + `QUANTUM`
on every return to user mode, and four paths return there without a
scheduling decision: a system call's return, `on_external`, the stack
fault fixup and a signal handler's start. A thread that kept making
system calls restarted its slice with each one and held its hart for
good: on one hart, an init that spawned a child looping on `getpid` and
yielded never ran again (Sherlock: 20,000,000 steps, against 301,173
with a child that spins without calls). The servers that hart 0's
interrupts wake, and a hart asked to leave, wait for a pick too, so
console input, network frames and hot-plug waited behind it, and the
network device's small receive queue drops frames while netd waits.

- **The slice is the thread's.** `pick` (`kernel/sched.s`), the only
  dispatch, stores now + `QUANTUM` in `PCB_SLICE` (174), a thread's own
  field that `claim` zeroes with the rest of the record; `resume` arms
  `stimecmp` from it, still no later than the earliest sleeper's time
  (`next_wake`). Every path into `resume` follows a pick for that
  thread: boot and `ksecondary` go to `pick`, a new thread or process
  is readied and picked, and `retry` runs after the pick that woke it.
  `on_timer` still writes `stimecmp`, which the pick after it replaces.
- **Its cost, the owner's choice.** A slice now includes the thread's
  own system calls, the lock waits in them and the interrupts hart 0
  serves while it runs; the 2026-11-21 neighbour case is unchanged,
  since time spent on other threads falls before the pick. Rejected
  (Dax): comparing the thread with the hart's last one (a stale
  `stimecmp`, and the alarm clamp to redo), and counting user ticks
  only (kernel time would be free to a thread that lives in calls).
- **Tests.** `test_the_timer_preempts_a_process_that_keeps_making_system_calls`
  (1 hart, and 3 harts with three children),
  `test_input_wakes_a_reader_while_another_process_keeps_making_system_calls`
  and `test_a_hart_held_by_a_process_making_system_calls_still_leaves`
  fail on the old `resume`; `test_an_alarm_set_by_a_busy_process_rings_on_time`
  guards the `next_wake` clamp, and fails without it. Starting a
  SIGALRM handler costs some 13,000 ticks wherever the alarm rings, so
  that test compares a loop of `getpid` with a loop of `yield`, each
  yield a pick that rings the alarm, rather than a fixed bound: without
  the clamp the `getpid` loop was 9,416 ticks later, with it the two
  matched to the tick.
- **One path no test tells apart.** A slice renewed when `on_external`
  returns to the interrupted thread survives every test (Granny's
  review: a console test tried did not discriminate); only reading
  `resume` rules it out.
- **Five tests that leaned on the old slice** (Dax's ruling). On one
  hart `test_ping_in_the_shell_says_each_reply` and
  `test_ifconfig_says_and_sets_the_address` lost their first ping: the
  shell's `close_strays` after a spawn was preempted into the exchange,
  which alone takes 76,175 of ping's 100,000 ticks; ping now waits
  1,000,000 ([ping waits a second for each
  reply](2026-12-03-ping-waits-a-second-for-each-reply.md)). On one hart
  `test_httpd_refuses_a_bad_config` found svcd's line inside httpd's,
  since `eprintln!` wrote each piece of its format with a call of its
  own; it now writes a line in one ([eprintln! writes a line in one
  call](2026-12-03-eprintln-writes-a-line-in-one-call.md)). On three
  harts `test_threads_on_two_harts_count_primes` saw rthreads' two
  threads use three harts, preempted now and back on the third: it asks
  for 2 to the machine's harts. And
  `test_getc_waits_for_input_and_only_eof_ends_it` counted 5 timer
  interrupts against at most 3 for the whole session, though none came
  while the reader waited (5 alike with waits of 300,000 and 900,000
  steps): it now reads `ticks` in the debugger before and after each
  wait of 200,000 steps and asks for the two to be equal, and fails
  against a program that spins.
- **The benchmark.** On main 895f975 alone `make benchmark` counts
  427,072,660 steps, and with this branch 405,526,706, 5% fewer; but
  that is how tee and fsd now chunk the pipeline's writes (fsd's user
  ticks 109.8M against 96.7M), not a faster kernel. Without tee the two
  are 278,454,396 and 278,588,893 steps: the fix costs 0.05% (Dax's and
  Granny's measurements).
