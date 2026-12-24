# 2026-11-29 · bin_disk starts from a copy

`bin_disk` cost 0.9 to 1.1 seconds a call, about 519 calls a run (16% of
the suite's summed time): a `tryfs` process for each of the 61 programs
and the directories, every time.

- **The /bin and /sbin image is made once per process for each disk size
  asked for** (`_system_image`, keyed on `blocks`, since the filesystem's
  size is fixed when it is made) and each call starts from a copy of its
  bytes; its texts, programs, `/etc` and users are still written per
  call. A warm call dropped to a few milliseconds, 0.13 s with users
  (their password hashing).
- **Nothing read the timestamps this changes.** The image's files are
  stamped when the template is made, not when each disk is. A grep of the
  tests found none that look at the time of a file in /bin or /sbin:
  `ls -l` tests strip the time or match the mode only, and tests that
  need a time set it (`utimes`).
- `tests/test_bin_disk.py` pins the result against the file-by-file
  construction (every path's type, mode, owner, contents and the free
  blocks, three shapes), and that one disk's changes do not reach the
  next; it fails if the template ignores the size.
