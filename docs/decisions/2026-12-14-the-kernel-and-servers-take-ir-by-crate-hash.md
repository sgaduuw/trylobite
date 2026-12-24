# 2026-12-14 · The kernel and servers take IR by crate hash (#198)

**Problem.** The kernel's and the servers' builds took each crate's
newest `*.ll` by file time. Two rustc of one release and commit
(Homebrew's and rustup's 1.100.1) share a target directory
(`toolchain.cargo_env` keys it by release and commit) but hash `core`
differently, and an up-to-date build writes no IR, so the other
toolchain's `core` could be the newer: undefined symbols, or worse.
Seen while fixing it: `detrytus ll` read a planted `core-*.ll` holding
no IR at all without complaint, beside the other modules, and made a
kernel 5,456 bytes smaller.

**Decision.** One rule for all three builds, the one the programs'
(`tools/fs.py`) already had: build with `--message-format=json`, and
take each crate's IR of the hash cargo's messages name for this build
(`toolchain.crate_hashes`, `toolchain.find_ir`, moved there from
`fs.py`). A staticlib (trykern, a server's own crate) has no hash in
the messages; it is cleaned before each build, so its IR is the one
written since the build started. The kernel's dependencies are the
crates of this build, not every `*.ll` of the directory.

**Rejected.** Keying the target directory by `rustc -vV` whole: the
same IR choice would still rest on file times within one toolchain
(a dependency's old version left beside its new one). Cleaning every
crate's IR before each build: `core` rebuilt every time.

**Test.** `tests/test_rust_work.py`: a newer `core` and `sha2` (kernel)
or a newer IR of each fsd crate beside this build's is not taken; red on
the newest-by-time rule. The kernel, fsd and ipd translations are the
same as main's but for their work directories' names.
