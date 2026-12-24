# 2026-12-24 · Programs in Tryst: `vi`

`bin/vi` is Tryst: the text (`text.tst`), what the editor holds
(`editor.tst`), motions and searches (`motion.tst`, `search.tst`),
changes (`change.tst`), the keys of each mode (`normal.tst`,
`insert.tst`, `ex.tst`), the file (`files.tst`) and the screen
(`screen.tst`). `less` read the same keys, so that part is
`tryst/trystd/keys.tst` now, for both.

**Two faults of the Rust version are gone.** An arrow arrives as an
Escape and more, and the editor takes back what the Escape did once it
sees the rest.

- With nothing typed yet, the Escape also dropped the insert's undo copy
  and its mark of a change, and that was not taken back. So `i`, an arrow,
  some text, Escape and `:q` quit without a word, the text lost. An insert
  is now over at the next key that is not the rest of a sequence. Up and
  Down in an insert keep the column they started from, too.
- `O` after an Escape was taken for the start of a sequence, so Escape and
  `O`, to open a line above, lost the `O` and the character after it.
  Terminals send `ESC O A` for an arrow only in application mode, which vi
  does not ask for: it reads `ESC [` only. `less`, which has no `O`, still
  takes both.

**Other differences.** A key vi does not know, such as F5, leaves insert
mode as it was. A character past ASCII is a letter for `w`, `b` and `e`,
and shows, where the Rust drew a blank; the control characters from 128 to
159 are still blanks. One past 9,841, two trytes that the console cannot
show, is one blank, and the cursor still stops at each of its trytes; when
the second is 10, as in U+267C, it ends the line, as in the Rust. Two
counts multiplied stop at 99,999, as one did. Ctrl-L does not clear the
screen first: every key writes every row.

**An undo copy is the file's text in one piece,** not a vector of lines.
Each change makes one, so a change to a big file costs less than in the
Rust; `u` splits it into lines again and costs more.

**Measured** (one hart, seed 1, clock 1,800,000,000; keys less the same
session without them). `small` has 3 lines, `big` 500 lines of 32
trytes, `huge` 4,000:

| | Rust | Tryst |
| --- | ---: | ---: |
| image, trytes | 28,288 | 22,704 |
| open and quit, `small` | 326,346 | 349,388 |
| 20 characters typed, `small` | 410,101 | 520,476 |
| 20 `x`, `big` | 8,130,713 | 5,771,631 |
| 20 `j`, `big` | 1,160,734 | 1,156,561 |
| `/499`, `big` | 1,170,779 | 613,157 |
| `:w`, `big` | 288,212 | 482,740 |
| 5 `x` and 5 `u`, `big` | 1,790,789 | 6,210,129 |
| `x` and `u`, `huge` | 1,824,466 | 9,077,864 |
