# 2026-12-23 · Programs in Tryst: ten that report, copy and move

`cp`, `date`, `df`, `dmesg`, `free`, `mv`, `stat`, `stty`, `tee` and
`uptime`, on the terms of `grep`, `sort` and `ls` ([Programs in Tryst:
grep, sort and ls](2026-12-23-programs-in-tryst-grep-sort-and-ls.md)).
Their Rust went in the same change; 7c6b385 is the last commit that has
it. The tests that were missing for them were written first and run on
the Rust.

- **A call that answers in more than a0 has a symbol of its own.**
  SYS_LOG gives where the next read starts in a1, and the console's size
  comes in a1 and a2. Tryst's `extern fn` gives back one word, so
  `tst_sys2` (`lib/tryst-sys2.s`) leaves the two in memory the caller
  names. `tools/fs.py` adds it only to a program that calls it (`dmesg`,
  `stty`), as it does the heap's and the print forms' calls.
- **`os::info` is a record of SYS_INFO's words now**, as `free` and
  `uptime` ask for four of them; `uname` takes its release from it.
- **`tee` copies 6,561 trytes at a time, as `cp` does,** where the Rust
  copied 243: each write to a file copies and sums its whole block, so the
  number of writes is the cost. A read still gives what there is, so a
  line typed or piped goes on at once.
- **Only `tee` has a heap,** for its list of open files. `cp` and `mv` make
  a path in an array on the stack.

**Two tests had held only for the disk these programs made.** A program of
at most 2,187 trytes is kept in the file system's tree, and five more are
now, so the disk has five blocks more free and another tree. The assertions
stay; what they stood on is fixed instead:

- `test_httpd_sends_a_page_again_without_reading_it` compared fsd's time
  over one request and six, whose request files, kept in the tree too, were
  of two sizes: here, two shapes of tree, and 17,814 ticks between them
  that no request had cost. The file is one size now, and a request
  more for the index, unchecked, costs fsd 4 ticks at one hart.
- `test_what_was_written_before_a_disk_filled_is_not_counted_as_dropped`
  has to have the disk fill between two writes, about 40 ms in which only
  one of its three guessed times had been, at one hart. It searches for
  the time now, and fails if there is none.

What differs from the Rust: `cp`, `mv` and `date` take text past ASCII,
where the Rust panicked; and an error is written whole, where the Rust's
line held 512 bytes.

**Measured** (one hart, seed 1, clock 1,800,000,000, less the same boot
with nothing typed; `big` is 59,049 trytes):

| | Rust, trytes | Tryst | Steps of | Rust | Tryst |
| --- | ---: | ---: | --- | ---: | ---: |
| `cp` | 10,741 | 4,101 | `cp big b2` | 633,378 | 621,174 |
| `date` | 11,016 | 2,472 | `date` | 183,159 | 177,577 |
| `df` | 5,273 | 1,386 | `df` | 164,847 | 163,670 |
| `dmesg` | 3,085 | 567 | `dmesg > /dev/null` | 339,430 | 336,349 |
| `free` | 3,982 | 1,109 | `free` | 186,569 | 184,293 |
| `mv` | 8,549 | 3,551 | `mv small s2` | 300,545 | 299,501 |
| `stat` | 11,175 | 3,829 | `stat small` | 286,823 | 267,679 |
| `stty` | 4,899 | 1,306 | | | |
| `tee` | 10,442 | 4,461 | `tee t < big > /dev/null` | 8,634,397 | 765,452 |
| `uptime` | 7,170 | 2,018 | `uptime` | 201,779 | 199,917 |

`cp`, `date`, `stat` and `tee` share the process's own page now, so each
takes a page less (`tests/test_program_pages.py`). `ls` grew by 387 trytes
for the times `stat` now gives, the others of the earlier programs by at
most 96; none takes a page more.
