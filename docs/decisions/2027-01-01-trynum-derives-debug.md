# 2027-01-01 · trynum derives Debug

The owner's ruling on `derive(Debug)`
([2026-12-06](2026-12-06-the-guest-test-programs-and-derive-debug.md)) keeps
`core::fmt` out of what trylobite builds for detrytus. `trynum` kept to it with
a `debug` feature, which `tryfs` turned on for its tests, and a check in
`tools/subset.py` that nothing else turned it on.

[trynum is for the host](2027-01-01-trynum-is-for-the-host.md) now, so the
owner made it an exception: its three types derive `Debug` plainly, and the
feature and the check are gone. `tools/subset.py` exempts `trynum`'s files from
`derive-debug`; for every other crate the rule stands.

**If a program on detrytus uses `trynum` again**, the exemption goes first.
