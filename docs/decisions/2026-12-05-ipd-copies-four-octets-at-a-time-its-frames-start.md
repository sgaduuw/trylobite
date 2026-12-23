# 2026-12-05 · ipd copies four octets at a time, its frames start words (#189)

A profile of httpd serving a file to the host (detrytus 3db93aa,
#189) put 61 guest steps on each byte, and two copies, both a tryte at
a time, at about a third of them. Eelco: looping over every byte is
the naive way; the buffers should be aligned.

- **`ip_tcopy` moves four octets with `bld` and `bst`** (detrytus ISA
  0.14), sixteen to a lap, then four, then one. Both work at any
  address, so no alignment of the TCP buffers is needed, but only on
  octets: `bst` keeps a value mod 2^32, so a code point would not
  survive. Everything `ip_tcopy` moves is octets (the send and receive
  buffers and frames). Each pair of loads comes before its stores, so
  `ip_tshift` still moves a buffer down over itself. The kernel's
  `memcpy` stays a tryte at a time off words: it copies anything.
- **Window 0 starts with the frames.** The kernel's `memcpy` takes 27
  words a lap only when both ends start a word. netd's buffers start
  their windows; ipd's frame being sent sat after the ten UDP slots of
  1,600 trytes, a tryte off a word, so every frame between them went a
  tryte at a time. The two frames are now first in window 0, each
  rounded up to a word, and a UDP slot is 1,602 trytes; asserts keep
  all of them on words.

Measured with the host's curl fetching 1,476,822 bytes over
`--net user --forward --live` (matched builds, fifth download):
1,829 to 2,011 KB/s before, 2,263 to 2,291 KB/s after. Steps a byte
served fell from 60.7 to 44.1: `ip_tcopy` from 10.1 to 1.2, the
kernel's `memcpy` from 9.3 to 3.2. The time fell less than the steps,
as the JIT does not run every instruction at the same cost. What is
left at the top: `ip_sum` (6.6 a byte), netd's `nt_find` (5.0) and
the kernel's receive scans (about 3.2), the next two the next change.

**Tests** (`tests/test_ipd_copy.py`): `ip_tcopy` and `ip_tshift`, taken
from `user/ipd.s` and run on their own, at lengths 0 to 20 and some
longer, every residue mod 3 of source and destination, and shifts down
by 1 to 5, against a copy a tryte at a time, with guards around each.
It failed with a store at the wrong offset in the lap, a tail one short,
and a load from the wrong offset. The network, TCP and httpd suites
pass as they were.
