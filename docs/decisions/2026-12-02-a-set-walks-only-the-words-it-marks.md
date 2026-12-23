# 2026-12-02 · A set walks only the words it marks

`Bits` kept one range of words, from its lowest bit to its highest, and
`empty`, `remove_all`, `add_all` and `count` walked all of it. Since
data is copied on write, an overwrite takes a data block near the start
of the disk while nodes come from the end, so each commit's walks over
`fresh`, `freed`, `held` and `used` spanned the disk: about 4 fsd steps
a disk block on every append ([File data is copied on write and
summed](2026-12-02-file-data-is-copied-on-write-and-summed.md)). A
change of its own (Eelco), since its failure mode is data loss.

- **Two levels of marks.** `sum` has a bit for each word (20 words at
  19,683 blocks) and `top` a bit for each `sum` word; `set` and
  `add_all` set them, the walks visit only marked words, `is_empty` is
  `top == 0`, and only `empty` clears them. Every nonzero word must be
  marked at both levels: a word the walks miss is a block `empty`
  leaves in `fresh` (a committed block written in place) or one
  `remove_all` leaves in `used` (leaked until the next mount). A mark
  over a word that is zero again costs a visit, nothing more.
- **`top` because one level was not enough.** With `sum` alone, the
  20-word scan in every `is_empty` and walk cost an append at 243
  blocks about 10,000 steps (194,814 against 184,630); `top` takes that
  back to 186,039.
- **No `trailing_zeros`.** The file server's build cannot use it
  (detrytus does not translate LLVM's `cttz`), so the walks shift, a
  byte at a time over a clear byte.
- **Tested against a model.** `three_sets_against_a_model` makes 20,000
  random changes to three sets, blocks from both ends of 19,683, and
  compares each with a plain array of flags, the running count
  included; it fails on each of six planted marking bugs.

**What it costs and saves**, fsd user steps per append (`echo 123456789
>> g`, (n = 25 less n = 5) / 20, a step trace at 1 hart, seed 1958, the
method of that entry's investigation), measured 2026-12-02:

| per append | 243 | 6,561 | 19,683 |
|---|---|---|---|
| before (8803633) | 184,630 | 210,480 | 264,278 |
| 8803633 and this change | 186,039 | 187,003 | 187,012 |

`Bits` itself now costs 2,100 to 3,000 steps of an append at every size
(1,400 to 52,000 before); the walks still grow a little with where the
marked words lie, within the bound of 20 `top` bits and 32 `sum` bits a
marked word. The server's image: 83,745 trytes before, 84,483 after, of
88,573; its stack 9,225 both, of 9,597.
