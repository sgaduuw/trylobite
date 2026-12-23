# 2026-12-23 · svcd logs every service (#333)

**Why.** logd had no user: this is the second part of its design, in
which a service is logged with nothing in its file.

**Decision.** `sbin/svcd/log.rs` opens the service's log at each start and
lends it to the spawn as svcd's own standard output and error.

- **The wait is 2 seconds, once, at boot.** init starts logd before svcd
  but does not wait for `/dev/log`. Measured (detrytus 4b53dc1, 1 and 3
  harts): as `/etc/init` ships the first look finds it, 20 to 33 ms after
  the program started; with logd listed after, 0.29 to 0.48 s. A wait at each
  start would hold up svctl's calls, which svcd answers in turn.
- **The descriptor is `FD_NOINHERIT`,** so a service has its log as 1 and
  2 only, and logd hears `NOTE_CLOSED` when the last process with it ends.
- **A handle's rules are set once** (logd). The service holds the very
  handle svcd set them on, so one that is broken into could else lift its
  limits and fill the disk. Once, not "root only", so that it holds for
  the handle whoever has it; a service that is root, as sshd, can still
  open `/dev/log` anew.
- **A service called `logd` has no log:** it would write in logd's own.
- **svcd kills itself if it cannot take 1 and 2 back,** as with its groups:
  its messages would go to a service's log for good.
- **What is wrong with the log never stops the service.** A number that is
  none is the default, said; a log that will not open is the console, said.
  A flag that is neither 0 nor 1 does make the file bad, as
  `svc.disabled` always has.
- **trysvc gives the numbers as text.** `trylog::number` reads them, as it
  does `/etc/logd`'s, and logd alone holds the ranges.

**What moved.** httpd's, sshd's and dhcp's lines are no longer on the
console. `log.console=1` brings a service's back, unstamped, which
detrytus-site relies on for httpd.

**Left out.** A new descriptor for the services that outlive a logd.

**Tests.** `tests/test_svcd_log.py`, with `tests/svcsay.rs` and
`tests/svcset.rs` as the services; the keys in `tests/test_svcd.py`, with `tests/svcparse.rs`.
