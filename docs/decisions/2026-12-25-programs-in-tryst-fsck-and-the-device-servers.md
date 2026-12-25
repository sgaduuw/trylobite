# 2026-12-25 · Programs in Tryst: `fsck`, `nulld`, `zerod` and `randomd`

`sbin/fsck`, `sbin/nulld`, `sbin/zerod` and `sbin/randomd` are Tryst.

**`fsck` uses `tryst/tryfs`,** the filesystem the file server runs, so what it
checks with is what wrote the disk. `tools/fs.py` names that crate to the
compiler only for a program whose source does. The Rust `crates/tryfs` stays,
for the host's disk tool.

**The checker keeps its tables on the heap.** It was ported before Tryst had
one, with room for 6,561 of each kind of record and the first 27 findings. Now
it takes a disk of any size and says everything it finds, as the Rust does.

**`block` in `tryst/trystd` reads the disk.** A `Window` is a block window that
only it can write, so `fsck` names no address. Its store, `disk.tst`, keeps six.

**`device` and `random` in `tryst/trystd`.** The three device servers are one
call of `device::serve` each. It has one mode, 0o666, which all three use. The
Rust `device` keeps `register`, for `logd`.

**`receive` gives all four words of a call.** A device's read has its size in
the fourth. It has a system call of its own, `lib/tryst-receive.s`: a fourth
word from `tst_sys2`, which many programs carry, took `less` into another page.

**One difference from the Rust, kept:** `fsck` writes a name past ASCII as its
characters. The Rust wrote the octets of its UTF-8, which the console shows as
other characters.

Otherwise the two say the same. Both checked 170 disk images damaged at random,
read from files in place of the disk: a word of a record, a node's header or a
superblock changed, or a record left out or moved, most with the sums made
right again. The device servers answered the same to every size of read and
write tried, a bad address, an unknown operation and an unknown handle.

No test in the suite has `fsck` without a file server, or with a disk that does
not mount, since the program comes from that disk. The damaged images had some
of the second kind.

**Measured** (one hart, seed 1, clock 1,800,000,000, less the same boot with
nothing typed):

| | Rust, trytes | Tryst | Steps of | Rust | Tryst |
| --- | ---: | ---: | --- | ---: | ---: |
| `fsck` | 50,683 | 34,464 | `fsck -v`, a disk of 243 blocks | 2,844,672 | 1,475,744 |
| `nulld` | 6,366 | 2,182 | `cat /bin/sh > /dev/null` | 1,786,323 | 1,714,092 |
| `zerod` | 6,438 | 2,179 | | | |
| `randomd` | 6,630 | 2,361 | | | |

`fsck` takes a page less (`tests/test_program_pages.py`).
