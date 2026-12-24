# 2026-12-03 · ping waits a second for each reply

`bin/ping` waited 100,000 ticks (0.1 s) for each reply, and the first
ping's exchange, an ARP request and reply and then the echo and its
reply, all through ipd and netd, takes some 76,175 of them on one hart
by itself. Anything else that ran meanwhile pushed it past the limit:
the CI loopback step already checks the second ping for that reason
(2026-12-02, svcd's start). With the timer slice counted from dispatch
("A slice starts when a thread is dispatched"), the shell's
`close_strays` after a spawn (78 `close` calls, some 48,000 steps,
`bin/sh/run.rs`) is preempted into the window, and
`test_ping_in_the_shell_says_each_reply` and
`test_ifconfig_says_and_sets_the_address` lost their first ping on one
hart (Dax's ruling).

- **The wait is now 1,000,000 ticks**, a second, as ipd's `IPD_RTO`
  waits before it sends a TCP segment again, and as a host's ping waits.
  A ping that gets no reply takes a second longer to say so; the tests'
  unanswered pings (10.0.0.9) fit their step budgets as they are.
- **No other limit moved.** `IPD_ARPWAIT` and trystd's `DNS_WAIT`
  (200,000) may have the same exposure beside a busy process on one
  hart; not measured here.
- **CI checks the first ping again.** The loopback step checked only
  seq 2, since the first was lost whenever dhcp and sshd ran in its
  window (2026-12-02, svcd's start); with the longer wait it checks
  seq 1 as well (the owner's call).
