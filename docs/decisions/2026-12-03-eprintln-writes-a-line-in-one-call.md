# 2026-12-03 · eprintln! writes a line in one call

Standard error is not buffered, and trystd's `_eprint` handed the
format straight to `write_fmt`, which writes each piece of it with a
call of its own: `eprintln!("{}: {}", name, why)` was several writes,
and another process's output could land between them. On one hart
with the timer slice counted from dispatch ("A slice starts when a
thread is dispatched"), svcd's
"svcd: started httpd" line landed inside httpd's refusal of a bad
config, and `test_httpd_refuses_a_bad_config` failed; on more than one
hart it could already happen. Every `eprintln!` was exposed, and so is
the error a `main` returning `Result` prints (`process.rs`).

- **One call per line.** `_eprint` formats into a `LINE_MAX` (512)
  byte buffer on the stack, as `Line` does, and writes it with one
  `write_all`; text longer than that goes out in 512-byte pieces, so
  nothing is dropped, only no longer whole. No allocation: eprint works
  when the heap has run out. httpd itself is unchanged (Dax's ruling).
- **Its stack.** The buffer is some 520 trytes of the caller's stack,
  as `Line`'s is, plus core::fmt's frames. A thread's stack has no guard
  page and may be as small as 729 trytes (`MIN_STACK`): one that small
  could run past it into the heap. `Builder::stack_size` says so;
  `MIN_STACK` is unchanged, since whether 729 holds an `eprintln!` was
  not measured.
- **Tests.** trystd's host tests count the write calls:
  `eprint_writes_a_line_in_one_call` (6 writes before, 1 now) and
  `eprint_writes_what_outgrows_a_line_in_pieces` (1,202 bytes in 3).
  The first takes its arguments from variables: rustc folds literal
  arguments into the format string, which leaves one piece and passed
  before the change. The tearing itself shows only with the slice
  counted from dispatch, at one hart, in the httpd test.
