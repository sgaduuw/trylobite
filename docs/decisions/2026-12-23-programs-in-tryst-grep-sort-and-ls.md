# 2026-12-23 · Programs in Tryst: grep, sort and ls

Tryst has a heap, `Vec`, `String`, `Drop` and print forms (detrytus
0737da9, the second part of its stage 3), and these three programs, which
its design named as the proof, are written on them. The Rust copies of all
fifteen ported programs are gone (the owner's decision); 4457dd2 is the
last commit that has them.

- **The heap's memory is `brk`'s.** Tryst's allocator asks its host for one
  function, `tryst_brk`, and its print forms for `tryst_write`: they are
  `lib/tryst-brk.s` and `lib/tryst-write.s`. `tools/fs.py` adds each only
  to a program whose compiled text names it, so one that uses neither is
  no larger. A program out of memory says so and ends, as for any panic.
- **Text is a `[Tryte]` in `tryst/trystd` now, not an address.** An
  argument, a variable and a name are views that carry their length, and
  the one address a program still handles is `argv`, which it hands to
  `env::args`. A path is copied, with its 0,
  into a buffer of its own for each call: one too long, or with a 0 in it,
  is refused there. An open file closes when its `File` goes out of scope.
  The programs before them moved to these calls. All but `fail` and
  `spin`, which call nothing, grew for it, by up to 378 trytes (`wc`, which
  prints with `write` now); none takes a page more.
- **`grep` keeps off the heap.** Its line is an array of 729 trytes on the
  stack, as the Rust's was, which saves the heap's page.
- **`sort` sorts pairs of numbers,** where a line starts and ends in one
  `Vec` of all the text: an element of a `Vec` cannot hold a borrow, and a
  `String` a line would be an allocation a line.
- **Output is written a buffer at a time,** where the Rust wrote a line at
  a time. So a complaint first writes what was listed before it, and
  `grep` writes before each read, or a line typed would wait for its
  answer.

**What differs from the Rust.** Text past ASCII: the Rust cut each tryte
to a byte, or panicked. Here `sort` orders by code point, two-tryte
characters included, and `grep` finds such a character, but not inside
another, and does not cut one in two at the 729th tryte. A character
whose second tryte is a newline's number (U+1F3D4 is -13 and 10), or a
separator's for `sort`, still ends the line or the field there, as it did
in the Rust and does in `wc`: text on the disk is one code point a tryte
(docs/filesystem.md), and what a line is belongs to the whole system.
`grep -v` no longer says an empty line after a line of exactly 729 trytes,
or a multiple. `ls` without `-a` does not look up the names it leaves out,
so it has no complaint of them.

**Measured** (one hart, seed 1, clock 1,800,000,000, less the same
boot with nothing typed; `words` is tools/benchmark.py's, `nums` 10,000
numbers):

| | Rust | Tryst |
| --- | ---: | ---: |
| `grep`, trytes | 9,390 | 3,227 |
| `sort`, trytes | 14,774 | 8,421 |
| `ls`, trytes | 18,106 | 6,153 |
| `sort words`, steps | 303,866,089 | 43,219,216 |
| `sort -n nums` | 340,764,463 | 85,752,434 |
| `sort -u words` | 305,325,642 | 45,922,285 |
| `grep ab words` | 6,419,998 | 5,752,226 |
| `grep -v e words` | 211,238,139 | 14,468,889 |
| `/bin/ls -l bin` | 2,909,208 | 1,956,930 |
| `/bin/ls bin` | 2,581,026 | 1,546,038 |

`sort` and `ls` now share the process's own page, so each takes a page
less (`tests/test_program_pages.py`).

**Tests.** `tests/test_grep.py`, `test_sort.py` and `test_ls.py` were run
on the Rust programs first; those of what differs say so.
`tests/test_trystd_tryst.py` calls each part of the library from inside a
program, a write cut short by a stop among them.
