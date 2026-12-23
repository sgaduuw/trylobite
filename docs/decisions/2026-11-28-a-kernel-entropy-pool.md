# 2026-11-28 · A kernel entropy pool

Eelco asked for the "defense in depth" route to randomness: not
programs reading the entropy CSR through the kernel, but a pool as
Linux keeps one, so that keys stay good even if the hardware source is
weak or seeded.

- **In the kernel, not a server** (Eelco's choice). Only ring 0 reads
  the `entropy` CSR and sees when interrupts come, and randomness must
  work from boot and survive any server dying. Zircon keeps its CPRNG in
  the kernel for the same reasons.
- **No cryptography of our own.** ChaCha20 and SHA-256 are RustCrypto's
  `chacha20` and `sha2` crates, the releases lib/rust/trycrypto locks;
  `tools/kernel.py` now passes the IR of the kernel crate's
  dependencies to `ll`. The design is Linux's: fast key erasure for the
  generator, reseeds at 1, 2, 4 ... 64 second intervals from the old
  key, the events and fresh CSR words. It costs some 5,000 trytes of
  kernel code.
- **Events are xored into a ring, not hashed.** The first version
  hashed each batch of eight interrupts into a SHA-256 input pool from
  the interrupt path: some 80,000 steps with interrupts off, enough
  to make a ping to the machine's own address time out. The ring only
  collects; the hash at the reseed mixes. Xoring in values an attacker
  knows takes nothing from what the ring already holds.
- **Seeded at the first draw, not at boot.** A reseed is five SHA-256
  blocks, some 100,000 steps; at boot it pushed the hot-plug tests'
  events to a point where boot had not finished.
- **The CSR is where real hardware plugs in.** On an FPGA a noise
  source sits behind the same CSR; a second source would call
  `random::stir`.
- **Tests repeat with `--seed` and `--clock`** and a fresh copy of the
  disk (a run writes to it, and another disk is other disk interrupts).
