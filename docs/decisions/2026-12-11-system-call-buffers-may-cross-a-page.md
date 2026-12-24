# 2026-12-11 · System-call buffers may cross a page (#256)

`info`, `hartinfo`, `proc`, `getcred`, `setgroups` and `spawnas`'
record refused a buffer that crossed a page with E_FAULT, though it was
all the caller's. A buffer on the stack crosses one whenever it happens
to sit at a page's edge: `os::process` met it whenever its stack was
that deep.

- **Fix:** `mem::span` looks up the buffer's one or two pages and
  `Span::at` gives where each word is. A word never crosses a page, as
  every page starts 2 above a multiple of 3. Misaligned buffers and
  trytes that are not the caller's still get E_FAULT.
- **getcred** copies the PCB's ids in at most two pieces
  (`Span::put`). Word by word through `Span::at` cost it 1,928 steps a
  call against 1,013 before, and fsd asks it on every request: 0.93%
  on `make benchmark`. It now takes 747.
- **The check** is `tests/test_page_buffers.py`: each call writes or
  reads a buffer across the stack page's upper edge, which is the own
  page's lower one, V_USER - 9841. proc, info and hartinfo prefill it
  with 13s and must leave what they leave in an ordinary buffer;
  getcred refills the groups setgroups read with 13s first. All ten
  cases fail with E_FAULT on 064ff5d's kernel.
- **Numbers** against 064ff5d: every program byte for byte the same,
  `make benchmark` 183,176,554 steps against 183,438,505, and the
  kernel's code 52,667 trytes against 51,500.
