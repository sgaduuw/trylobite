# 2026-12-22 · The file server's costly checks are debug asserts

**Why.** `Fs::settle` checks that the counts of the blocks in use and
held, which it keeps as blocks change and which the free count and the
release read, agree with a walk of the two sets. The Rust has those
checks as `debug_assert!`s. The Tryst port had them as `assert`s, run on
every call that changes the disk, at about 11,000 steps a call on a disk
of 6,300 blocks in use, and they were taken out ([fsd in
Tryst](2026-12-22-fsd-in-tryst.md)), so that only the tests' `counts_ok`
held the counts. detrytus 1bad71e gives Tryst `debug_assert` and
`debug_assert_eq`: emitted only by `detrytus tryst --checks` and in test
images, and in any other build not at all, though type-checked in every
one (detrytus docs/tryst.md, section 9).

**Decision.** Settle's two checks are `debug_assert_eq`s, the walk
inside them, so the shipped server pays nothing for them: its section
and the kernel image are byte for byte what they were before the checks
went back in. Checks that cost a server's every call go in such asserts;
the server runs them in a checks build:

- `FSD_CHECKS=1` (any value but none) builds the server with its debug
  asserts (`tools/server.py --checks`). The Makefile and
  `tests/conftest.py` both read the variable, so `FSD_CHECKS=1 make` and
  `FSD_CHECKS=1 uv run pytest` build the same server.
- A section built with them says so on its first line (`CHECKS_LINE` in
  `tools/server.py`), and the Makefile builds one of the other kind
  again. The compiler's output does not tell the two apart, and pytest
  builds the section in place without make, so without the line a
  checks build left by the tests would pass for an up-to-date shipped
  one, and the other way round.
- CI's `fsd-checks` job builds that way and runs the file system's guest
  tests on it: `tests/test_files*.py` (the calls that change the disk),
  `test_full_disk.py` (the reserve, and the release settle writes),
  `test_fsck.py` (fsck over what the server wrote) and `test_fsd_slots.py`.
  It is not a required check. A last step checks that the section the
  tests ran had the line, so the job cannot quietly test the shipped
  build. The Tryst test images run the checks too, on every settle of
  tryfs's own tests (Measured, below).

What stayed an `assert`, or unchecked, and why:

- `Fs::format`'s check that the first inode it makes is `ROOT_INO`, the
  Rust's other `debug_assert!` in `fs.rs`, and `Tree::put`'s refusal of
  an inline key, the Rust's `debug_assert!` in `tree.rs`: a compare
  each, kept in every build, by the owner's decision. The format check
  runs once per file system made, so a debug assert would save nothing.
  The put check costs a compare against a put's descent and copies of
  thousands of steps, and it stops a loss that would otherwise be
  silent and written to disk: an inline value put back from an Item
  keeps only its first VALUE_MAX words. `panic_put_inline.tst`, built
  as a program without checks, holds it. The rule: a check whose cost
  matters (settle's walk of every block) is a debug assert; a cheap
  one, or one that guards against damage the disk would keep, stays an
  `assert`, whatever the Rust had.
- `has_one` and `without_one` (`tryst/fsd/mode.tst`) do not check that
  their bit is a single one, for the steps; the test
  `the_named_bits_are_single_bits` holds what callers pass. A debug
  assert there would add the check to a checks build at no cost to the
  shipped one; not done here, as its comment chose the test.
- `MemStore::word` (`tryst/tryfs/mem.tst`) skips the stale-store check
  because it costs about 40% of the tests' steps. The store is the
  tests', and a debug assert would run in every test image, so it
  would cost the same.

**Measured.** At detrytus 1bad71e: the shipped section is unchanged
(`cmp` against the build before the checks went in), image 70,407
trytes, deepest call chain 5,838 of 29,508; the checks build is 70,647
trytes, with the same chain. `make fsbench` is unchanged (boot
1,597,490, create 125,849,540, ls 128,799,677, lookups 25,495,283
steps), as it must be with the same image. The Tryst test images, which
run the checks at every settle, cost little more: `tests.dti` 47,402,480,403 steps against 47,400,849,374, and
`model_image.dti` 46,636,948,823 against 46,633,946,875; the sweeps,
power and fsd images are unchanged (`detrytus run --stats`), all well
inside their Makefile budgets.

**Tests.** `tests/test_fsd_build.py`: the shipped section calls no
`Bits::count`, a checks build calls it from settle and starts with the
line, `make FSD_CHECKS=1` passes `--checks`, and a section built the
other way is built again, each seen to fail with the code under it
broken; `tests/test_server_build.py`: `--checks` reaches the build and
is refused for the IP server. With `Bits::remove_all` made to miscount
by one, `test_unlink_frees_a_file_and_refuses_what_it_cannot_remove`
passes on the shipped build and fails on the checks build, the server
ended at the call after the first commit that freed blocks. Then `make
clean`, `make kernel`, the suite on the shipped build (`uv run pytest -n
auto --dist worksteal`: 2,903 passed, 1 skipped, 2 xfailed), the CI job's
set on the checks build (199 passed, 1 skipped), the Tryst test images,
`make tryst-run-panics` and `make tryst-carried`.
