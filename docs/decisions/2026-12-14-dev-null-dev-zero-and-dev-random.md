# 2026-12-14 · /dev/null, /dev/zero and /dev/random (#297)

**Why.** Part 3 of #297: the devices themselves, on the file server's
`/dev` and the kernel's `pass` ([/dev in the file
server](2026-12-14-dev-in-the-file-server.md), [pass: a server hands a
held call to
another](2026-12-14-pass-a-server-hands-a-held-call-to-another.md)).

**Decision.**
- Each device is a Rust program of `sbin/` (`nulld`, `zerod`,
  `randomd`), not a server of the image. The owner chose disk programs:
  they are Rust through trystd as every program is (the rule of #226),
  take no image page, and a device goes by editing `/etc/init`. They
  need the disk, but `/dev` needs the file server anyway.
- `/etc/init` names them as `device NAME PATH ARGS`. init takes the
  devices descriptor whenever the file server registers (a new one
  knows no devices) and keeps it at `DEVICES_FD`, never inherited;
  before starting a device's program it asks for the name's grant and
  puts it at `DEV_FD`, which it empties again before the next program,
  so each holds its own grant and no other. A device's program that
  ends is started again as any program line's is, and registers its
  name afresh.
- trystd's `device::serve(mode, fill)` is the whole of each server:
  register, close the grant, give handle 0 to each open passed from the
  file server (a pass from anyone else is `E_PERM`: the passer's number
  is the only proof of fsd's check), answer reads with `fill` up to 243
  trytes, and take writes whole. `ReceivedW::Call` now carries the
  call's four words, since a read needs the buffer and its length.
- `/dev/random` gives bytes, 0 to 255 a tryte, as trystd's `random`
  does, so a Rust program reads it into `[u8]` as on Unix. All three
  are 0o666. `ls -l` shows a device as `c` and `stat` as a character
  special file (`FileType::is_char_device`, std's name).

**Test.** `tests/test_devices.py`: with the three device lines, init
starts them; `hello > /dev/null` prints nothing; `ls /dev`, `ls -l` and
`stat` show them; a Rust program (`tests/rdev.rs`) reads 100 zeros, 64
random bytes that are not all alike, writes 500 to `/dev/null` and
reads 0 back; Trice (`tests/tdev.tc`) and assembly (`tests/adev.s`) the
same through the file server's open. Nothing of them is on the disk.
Without the lines, `/sbin/nulld` run by hand as root cannot register,
`hello > /dev/null` fails, and `/dev` stays empty. Red before init knew
`device` lines (`no server named device`, every open `E_NOENT`).
