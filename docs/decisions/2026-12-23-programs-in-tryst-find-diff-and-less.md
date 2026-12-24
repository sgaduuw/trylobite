# 2026-12-23 · Programs in Tryst: `find`, `diff` and `less`

`bin/find`, `bin/diff` and `bin/less` are Tryst. `less` brought
`tryst/trystd/console.tst`, a descriptor for the console and its keys, and
`io::is_terminal`.

**A pattern, a line and a search are trytes.** The Rust ones worked in
octets. So `find -name 'h?'` finds a name with a euro sign, `diff` tells apart
two characters 256 from each other, and `less` shows and finds both. A
character past 9,841 is two trytes on the disk. `?` and `[...]` take a tryte,
so such a character needs two of them; `less` gives the first no column,
since the console prints nothing for it.

**A key in `less` is a tryte.** The Rust had an enum of keys. Here an arrow
is the control character that does the same (Up is Ctrl-P), and Home and End
are numbers below 0. (A character typed past 9,841 reaches a reader cut to a
tryte, which may be below 0; `less` takes that for no key.) With the enum the
program was 10,260 trytes, a page more than it takes now.

**Two differences on `less`'s last row.** `(END)` is cut to the screen's
width as the file's name is, and a search being typed no longer has reverse
video turned on and off before it, which showed nothing.

**Measured** (one hart, seed 1, clock 1,800,000,000, less the same boot
with nothing typed). `a` and `b` are 400 lines with 25 lines written over;
`less a` is a session of Space, G, a search and q on 24 rows of 80:

| | Rust, trytes | Tryst | Steps of | Rust | Tryst |
| --- | ---: | ---: | --- | ---: | ---: |
| `find` | 12,019 | 7,824 | `find /` | 1,993,931 | 1,868,320 |
| | | | `find / -name '*s*'` | 2,001,134 | 1,977,308 |
| `diff` | 15,407 | 8,121 | `diff a a` | 666,621 | 638,437 |
| | | | `diff a b` | 1,199,999 | 900,318 |
| | | | `diff -u a b` | 1,435,502 | 982,889 |
| `less` | 15,028 | 9,735 | `less a > z` | 399,610 | 397,370 |
| | | | `less a` | 954,025 | 942,324 |

Each shares the process's own page now, so each takes a page less
(`tests/test_program_pages.py`). `less` has 108 trytes left before it takes
one again.
