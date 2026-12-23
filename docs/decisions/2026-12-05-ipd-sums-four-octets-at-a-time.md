# 2026-12-05 · ipd sums four octets at a time (#189)

After #191 and #192 a byte served cost 34.1 steps, and `ip_sum` was the
largest share at 6.0: two octets a lap, a multiply each. Eelco chose a
wider sum over checksum offload in the NIC, which would change the
platform for what is now about a step a byte.

- **`ip_sum` adds `bld`'s 32-bit words,** four to a lap, then one at a
  time. Their ones'-complement sum folded to 16 bits is the sum of the
  octets as little-endian 16-bit words, as 2^16 is 1 in it; times 256
  and folded it is the big-endian one, so the byte swap costs one
  multiply a call. The 0 to 3 octets left start at an even offset and
  are added a pair at a time, as before, and so is the starting sum.
- **Folded at 2^40.** Frames are to grow to a page (19,683 octets), and
  that many 32-bit words overflow a word as a plain sum, so a lap that
  takes the sum past 2^40 folds it at 2^32 (also 1).

Measured as for #191 (detrytus 3db93aa, matched builds, 1,476,822
bytes over `--net user --forward --live`): steps a byte served 34.1 to
28.7, `ip_sum` 5.97 to 1.14; fourth and fifth downloads 2,594 and
2,687 KB/s before, 2,358 and 2,977 after (run to run, the time is
noisy at this size).

**Tests** (`tests/test_ipd_sum.py`): `ip_sum`, taken from `user/ipd.s`,
at lengths 0 to 40, some longer and a page, each at three alignments and
four starting sums, against RFC 1071 a pair at a time; and all-ones and
all-zero octets, where a fold must keep 0xffff apart from 0. It failed
with no byte swap, a wrong fold constant, a word read twice, and no fold
at 2^40.
