# 2026-12-24 · The Tryst servers share their kernel calls (#226)

`tryst/trysrv` holds the kernel calls that the disk server and the network
server had word for word: `copy_in`, `copy_out`, `exit`, `getpid`, `give`,
`physical`, `procinfo`, `register_as` and `set_name`, and `reply` as the
network server had it, with its answer. The pipe server, the next to be
ported, needs six of them. Each server names the crate through
`tools/server.py`, and its sources call it `trysrv::`.

**A call moves there when a second server needs it as it is.** Until then
it stays in the one server's `sys.tst`. So do `receive`, whose assembly
has each server's own label, and the device's registers with their fences,
which `tests/test_driver_fences.py` reads in `sys.tst`.

**The file server keeps its own.** It makes its calls through
`fs_syscall`, not `builtin::sys`, and shares only `exit` by name.

**What a caller must see to moved with the calls:** `copy_in` and
`procinfo` write where they are told, which `trysrv` cannot check, so the
servers say at the call why the address is good.

**Nothing changed in the image:** both servers' sections compiled to the
same instructions before and after, label names apart.
