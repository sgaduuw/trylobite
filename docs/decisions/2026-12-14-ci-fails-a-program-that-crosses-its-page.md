# 2026-12-14 · CI fails a program that crosses its page (#270)

A program of `bin/` or `sbin/` that grows into a page more needs that
page of RAM in every process that runs it, and nothing caught one: the
#223 plan's stop condition was checked by a person comparing sizes by
hand before each PR, with `su` 358 trytes and `grep` 681 short of their
next pages (detrytus 011a29d).

- **The kernel's pages, not a flat page.** #270 asked for an image of at
  most 19,683 trytes, but `spawnw` already loads images past their own
  page (`sshd` takes nine), and 41 of the 64 programs of `bin/` and
  `sbin/` take more than one. What the plan stops on is a program ending
  in a later page than it did, by `mm.rs`'s rule: the first `EXEC_LOW`
  (9,843) trytes of the image share the process's own page, and each
  further 19,683 take a page more. So `tests/test_program_pages.py`
  records each program's pages past its own (`PAGES`, absent is none)
  and fails a program that takes more, naming its size and how far it
  is over.
- **The record only falls.** A program that takes fewer pages than
  recorded fails too, until `PAGES` is lowered in the same change, as
  the subset baseline is: otherwise a shrink would leave a page of slack
  for the next growth to fill unseen.
- **`MAY_CROSS`: `ssh`, `sshd`, `ssh-keygen`,** beside the reason
  (decision 11 of the #223 plan). `su` and `ntpd`, which the plan also
  let cross for a time, are back in their pages and held like the rest.
- **Test programs warn** (decision 9): `tests/*.rs` and the like are in
  `PAGES` too, and one in another page is a pytest warning, not a
  failure.
- **Built once.** The sizes come from `built`, the program cache the
  suite's first process fills, so the check builds nothing of its own.

**Test.** Seen red with `grep` grown past its page by a long string
(1,818 trytes over), with `bin/su` recorded a page too high (the
"lower PAGES" message), and with `tests/dhcpsd.rs` grown past its page
(a warning, the test green).
