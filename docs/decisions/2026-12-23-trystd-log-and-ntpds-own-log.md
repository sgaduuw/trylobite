# 2026-12-23 · `trystd::log`, and ntpd's own log (#333)

**Why.** The third and last part of logd's design: a log for a root
program that svcd does not start.

**Decision.** `trystd::log` is the two calls, `open` and `set`, which svcd
now makes through it too. `set` has the console copy with the design's
three rules, as svcd sets that.

- **ntpd opens its log for each line.** It has a line at its first step and
  at a big one, and after three rounds with no answer. So it needs no wait
  for logd at boot, and finds one that was started again, which a service
  holding its descriptor does not.
- **What cannot be logged goes to the console,** with no word on why.
- **`ntpd -q` and `-n`, and "setting the clock: not allowed", stay where
  they were:** they answer whoever started them. A daemon that root types
  at the shell is a daemon still: that nobody answers it is in the log.

**Left out.** A line for each small step, which would be one every 17
minutes; `log` in Tryst's trystd, until a program there wants it.

**Tests.** `tests/test_ntp.py`; `tests/test_svcd_log.py` for svcd's use.
