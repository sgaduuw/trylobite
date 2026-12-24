# 2026-12-14 · /dev in the file server (#297)

**Why.** Programs need `/dev/null`, `/dev/zero` and `/dev/random`, and a
redirect to `/dev/null` while its server is not running must not make a
file there that fills the disk unseen. The owner chose devices
registered by servers, one process per device, over a `devd` serving
them all, and a capability over any check by user id for who may
register.

**Decision.**
- fsd keeps `/dev` in memory. On the disk it is an ordinary directory,
  root's, 0o755; fsd answers a last name in it from its table only, so
  an unregistered name is `E_NOENT` even with `O_CREAT`, and nothing is
  made, removed or renamed there (`E_PERM`; `/dev` itself `E_BUSY`).
- `FS_DEVICES` gives one devices descriptor to fsd's parent, init, once,
  and makes `/dev` if it is missing. `IO_GRANT` on it gives a grant for
  one name, which init passes to the device's server at `DEV_FD`. The
  server registers with `IO_MKDEV` on the grant. Root without the grant
  cannot register, which is the point: the kernel checks a descriptor,
  not a convention.
- An open of a device is checked against its mode in fsd and handed to
  the server with `pass` ([pass: a server hands a held call to
  another](2026-12-14-pass-a-server-hands-a-held-call-to-another.md)); a
  failed pass is `E_NOENT`, as the server has gone. A device goes with
  its server (`NOTE_ENDED`).
- The devices and grant handles sit above fsd's files: `NFILE` drops
  from 243 to 216, leaving handle 216 for the devices descriptor and 26
  for grants, within `NHANDLE` (243). 216 open files is still more than
  any test or service holds.
- A device's inode number is 3^15 plus its slot, past any inode a disk
  can have, so `ls -i` and `stat` never confuse one with a file.
- `IO_MKDEV` (−9) and `IO_GRANT` (−10) are `IO_` operations, so neither
  can be forged with a plain `call`; `IO_FIRST` is −10.

**Test.** `tests/test_dev.py`: init takes the devices descriptor (a
second take is `E_PERM`), grants `tst` to a device server, which
registers it; an open with `O_CREAT` reaches the server and its
descriptor writes and reads; `stat` and a listing show it; an
unregistered name is `E_NOENT` with free blocks unchanged; mkdir,
unlink, rename and rmdir of `/dev` are refused; a second registration
of a held name is `E_BUSY`; the name goes when its server is killed.
Another process asking for the devices descriptor is `E_PERM`. Red
with the overlay off: the open made a file on the disk, whose read was
refused where the device's server answered.

**Next.** Part 3: `nulld`, `zerod` and `randomd`, init's grants from
`/etc/init`, and the shell's `> /dev/null`.
