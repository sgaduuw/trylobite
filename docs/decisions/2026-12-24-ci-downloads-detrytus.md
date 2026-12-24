# 2026-12-24 · CI downloads detrytus

The pin moved 23 times in the 14 days to 2026-12-24. After each move
every job built detrytus from source, 100 to 136 s in the run of #384's
merge to `main`, and jobs that build one commit each get a binary of
their own (seven jobs of #387's run made seven, by the digests it
printed), while built programs are kept per binary.

detrytus now publishes a binary of each push to its `main`
(its CONTEXT.md, 2026-12-24), and `.github/actions/detrytus` downloads
the pinned commit's.

- **Its signature decides.** GitHub's attestation must say that detrytus'
  `publish.yml` built it, on `main` and on GitHub's own runners, from the
  commit `detrytus.rev` pins. Checked by
  running the step with that commit's binary, which it took, and with
  another commit's, one with a byte added and one said to be another
  workflow's, which it refused.
- **Anything else is built from source, as before.** A binary that does
  not verify shows as an error in the run, which goes on. None at all is
  a warning: a pin too new (the first binary took under 3 minutes from its
  push), over 90 days old, or not the last commit of its push. A download
  that fails must cost minutes, never the run.
- **The cache holds only what is built.** The download is 12 MB, and a
  cache would put a second binary under a pin.
- **`tools/install-detrytus` still builds**, on every machine that is not
  CI's: the only binary published is for x86-64 Linux.
