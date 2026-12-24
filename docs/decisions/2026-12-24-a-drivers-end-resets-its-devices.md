# 2026-12-24 · A driver's end resets its devices

The kernel freed a dead driver's pages while its device still held one.
The network server nearly always has a receive buffer given, so when it
was killed the next frame overwrote the free list's link in that page and
the kernel panicked; a server started again had its first buffer ignored.
Both were seen on 1 and 3 harts (`tests/test_driver_dies.py`).

**The devices got a RESET register** (detrytus#235), at one offset on
each, so the kernel resets any driver's device with one store and knows
nothing else about it. The kernel does it, not the next driver: the pages
are free, and may be used, long before there is one. The other way, for
the kernel to keep the pages while the device has them, would have lost a
page at each death and the next driver its first frame.

**Before the pages are freed.** `rk_drv_ended` ran from `wait::bury`,
after them; it now runs from `rk_release`, before. Only a process matters
here: a thread may not `drive` a device (its registers are mapped in the
process's leaf table, and would stay there after the thread's end).

**A disk write in flight is dropped,** as in a crash (the owner's choice).
The disk server answers a call only when its command is done, so nobody
was told that it was written.

**The disk's half was never seen to do harm.** Its command ends by
itself, and in rounds mode the kernel's "process killed" line takes longer
than it does. So the test for it reads the disk's registers after the
server's end, which depends on no timing.

**In assembly,** because the Rust subset has no fence on device accesses.
That "the kernel needs none"
(`2026-12-24-the-drivers-fence-ram-against-their-devices.md`) is no longer
true: this one is between a device's writes and the pages' next use.
