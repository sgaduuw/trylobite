# 2026-12-13 · Only the IP server may use the network (#281)

netd served `NT_SEND`, `NT_RECEIVE` and `NT_LISTEN` to any caller that
looked up `net`, so any user could put frames on the wire in the IP
server's name (ARP, segments into its connections), read its traffic,
or take its frame notices by listening. #275 closed the same hole on the
disk; this applies the same rule.

- **The disk's shape.** netd serves frames only on its one descriptor,
  which `NT_OPEN` gives only to its parent, init; init keeps it as
  `NET_FD` (`NDESC - 2`) marked `FD_NOINHERIT` and clears the mark only
  around the IP server's spawn. `init_opendisk` became `init_opendev`,
  for either device. Any other plain call, and `NT_OPEN` from another
  process, is `E_PERM`. `NET_PROTOCOL` moves to 3.
- **`NT_ADDRESS` stays a plain call anyone may make.** The interface's
  address is no secret (trystd's `mac_address` reads it), and keeping it
  plain spares the tools a descriptor.
- **Listening is a new generic descriptor operation, `IO_LISTEN` (−8),**
  and `IO_FIRST` moves to −8, as `IO_SHUTDOWN` and `IO_TIMEOUT` moved
  it. A descriptor call can only carry an `IO_` operation, and listening
  had to come through the descriptor or anyone could take the IP
  server's notices. Its meaning is general (tell me when a read would
  not wait), so another server may take it later; every server already
  answers an `IO_` operation it does not take with `E_INVAL`. Chosen
  over overloading `IO_READ` (a size of 0 meaning listen), which would
  hide a second operation in an argument. Send and receive are
  `IO_WRITE` and `IO_READ`, so `write` on `NET_FD` sends a frame.
- **ipd** keeps its lookup of `net`, for `NT_ADDRESS`, the protocol
  check, and to know whose `NOTE_SIGNAL` and `NOTE_ENDED` are the
  network's; frames go through `NET_FD`.
- **Tests.** Builds with the IP server open the network in program 0
  (`OPEN_NET`), spawn ipd, then close it; `tests/test_net.py`'s runs open
  it in program 0 and send their calls on it.
